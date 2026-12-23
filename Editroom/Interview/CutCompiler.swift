import Foundation

/// The same immutable projection feeds audition, application, and the receipt.
enum CutCompiler {
    /// Literal anchors are checked after normalization. Compare full numeric tokens
    /// separately: 百分之十 is a substring of 百分之十五.
    static func includes(_ anchors: [String], in text: String) -> Bool {
        let whole = InterviewEvidence.normal(text)
        let numbers = Set(InterviewIntent.numbers(text))
        return anchors.allSatisfy { value in
            whole.contains(InterviewEvidence.normal(value)) && numbers.isSuperset(of:InterviewIntent.numbers(value))
        }
    }
    private struct Piece {
        let index: Int
        let words: Range<Int>
        var frames: Range<Int>
        let join: CutJoin?
    }
    /// Only deterministic values enter the digest. Instance IDs are allocated by ContentEdit.
    private struct Contract: Encodable {
        let source: String
        let recipe: CutRecipe
        let rate: ZsirFrameRate
        let layout: [[Range<Int>]]
        let total: Int
        let members: [Member]
    }
    private struct Member: Encodable {
        let track: UUID
        let asset: UUID?
        let sourceUs: Int64
        let recordUs: Int64
        let durationUs: Int64
        let pair: Int?
        let hidden: Bool
        let audible: Bool
    }

    static func compile(_ recipe: CutRecipe, in evidence: InterviewEvidence, previous: CutPlan? = nil) throws -> CutPlan {
        let p = evidence.project, time = evidence.time
        var doc = evidence.doc
        for (i,frame) in evidence.acousticEdges {
            let boundary = time.seconds(frame)
            let end = doc.words[i].end
            doc.words[i].end = boundary
            if i+1 < doc.words.count, doc.words[i+1].owner == doc.words[i].owner,
               abs(doc.words[i+1].start-end) < 0.00001 {
                doc.words[i+1].start = boundary
            }
        }
        let limit = try time.cap(recipe.maximumMs)
        guard !recipe.blocks.isEmpty, recipe.blocks.count <= 100,
              Set(recipe.blocks.map(\.segmentID)).count == recipe.blocks.count else {
            throw MCPToolError("草稿为空、段数过多或段 ID 重复。")
        }
        var parts: [Piece] = [], used = Set<Int>(), risks = Array(repeating: [String](), count: recipe.blocks.count)
        var warnings = [String]()
        var excluded = Set<Int>()
        func resolve(_ r: CutRange, inside bounds: Range<Int>) throws -> Range<Int> {
            guard let a = evidence.positions[r.first], let b = evidence.positions[r.last], a <= b,
                  bounds.contains(a), bounds.contains(b) else { throw MCPToolError("词不在该候选内，或词序错误。") }
            return a..<(b+1)
        }
        for (i,block) in recipe.blocks.enumerated() {
            let c = try evidence.candidate(block.candidateID)
            guard c.occurrence == block.occurrenceID else { throw MCPToolError("scope_mismatch：原话出现位置不符。") }
            let keep = try resolve(block.keep, inside: c.words)
            let protected = try block.protect.map { try resolve($0, inside: keep) }
            guard used.isDisjoint(with: keep) else { throw MCPToolError("请勿重复使用同一处原话。") }
            used.formUnion(keep)
            var cursor = keep.lowerBound
            func include(_ range: Range<Int>, _ join: CutJoin?) throws {
                guard !range.isEmpty else { return }
                try join?.validate()
                let a = doc.words[range.lowerBound], b = doc.words[range.upperBound-1]
                guard a.owner == b.owner, a.start < b.end else { throw MCPToolError("unsupported_mapping：说话轨道或时间不连续。") }
                let frames = time.frame(a.start,.down)..<time.frame(b.end,.up)
                if evidence.acousticEdges[range.lowerBound-1] != nil || evidence.acousticEdges[range.upperBound-1] != nil {
                    warnings.append("acoustic_boundary")
                }
                parts.append(.init(index: i, words: range, frames: frames, join: join))
            }
            let startCount = parts.count
            for e in block.exclude {
                try e.join.validate()
                let range = try resolve(e.range, inside: keep)
                guard range.lowerBound >= cursor, !protected.contains(where: { $0.overlaps(range) }) else {
                    throw MCPToolError("locked_object：不能删除保护词或重叠排除。")
                }
                // A filler suggestion is never authority to erase a meaningful word.
                let deletion = InterviewEvidence.normal(doc.text(range))
                if ["就是","不","没","没有","不能","并非","必须","只有","如果","除非"].contains(deletion) ||
                    (!InterviewIntent.numbers(doc.text(range)).isEmpty && e.join.kind == "filler") {
                    throw MCPToolError("must_keep_missing：不能直接把条件、否定、数字或「就是」当作口误去掉。请改选完整原话。")
                }
                excluded.formUnion(range)
                try include(cursor..<range.lowerBound,e.join)
                cursor = range.upperBound
                risks[i].append("去除「\(doc.text(range).prefix(24))」，建议对照原声")
            }
            try include(cursor..<keep.upperBound, block.joinAfter)
            guard parts.count > startCount else { throw MCPToolError("不能移除整段全部原话。") }
            if cursor == keep.upperBound, let last = parts.popLast() {
                parts.append(Piece(index: i, words: last.words, frames: last.frames, join: block.joinAfter))
            }
        }
        guard parts.count <= 500 else { throw MCPToolError("一次剪点过多，请分段处理。") }
        let words = doc.words
        let permitted: Range<Int>
        switch evidence.scope {
        case .range(let a, let b):
            let low = time.frame(a,.up)
            permitted = low..<max(low,time.frame(b,.down))
        case .words(let s): permitted = time.frame(s.start,.down)..<time.frame(s.end,.up)
        default: permitted = 0..<time.frame(doc.assetID.flatMap { p.asset($0)?.duration } ?? p.duration,.up)
        }

        func bounds(_ part: Piece) -> Range<Int> {
            if case .excerpts = evidence.scope, let r = evidence.passages.first(where:{ $0.contains(part.words.lowerBound) }) {
                return time.frame(words[r.lowerBound].start,.down)..<time.frame(words[r.upperBound-1].end,.up)
            }
            return permitted
        }
        for j in 1..<parts.count {
            let left = parts[j-1], right = parts[j], i = left.index
            var out = left.frames.upperBound, enter = right.frames.lowerBound
            let a = left.words.upperBound-1, b = right.words.lowerBound
            let contiguous = a+1 == b && words[a].owner == words[b].owner && bounds(left) == bounds(right)
            if left.join == nil { warnings.append("join_defaulted") }
            if words[a].owner != words[b].owner { risks[i].append("跨片段，请核对主声") }
            if contiguous && out > enter {
                // Only a pair of retained words can share a fractional frame.
                guard out-enter <= 1 else { throw MCPToolError("unsupported_mapping：两段原话时间重叠。") }
                enter = out
                risks[i].append("相邻词共帧，已保留一次")
            }
            let target: Int
            if let ms = left.join?.targetMs {
                target = time.frame(Double(ms)/1000, .toNearestOrAwayFromZero)
            } else if contiguous {
                target = max(0,enter-out)
            } else {
                target = 0
                warnings.append("preserve_unavailable")
            }
            // An untranscribed gap is not necessarily silent. Use only adjacent room
            // in the same occurrence. Never count the same source frames twice.
            var tail = 0, head = 0
            if a+1 < words.count, words[a].owner == words[a+1].owner {
                tail = max(0, min(bounds(left).upperBound,time.frame(words[a+1].start,.down))-out)
            }
            if b > 0, words[b].owner == words[b-1].owner {
                head = max(0,enter-max(bounds(right).lowerBound,time.frame(words[b-1].end,.up)))
            }
            let takeTail = min(target,tail)
            let takeHead = min(target-takeTail,contiguous ? max(0,head-takeTail) : head)
            out += takeTail
            enter -= takeHead
            if takeTail+takeHead < target {
                warnings.append("join_clamped")
                risks[i].append("只可留 \(takeTail+takeHead) 帧停顿")
            }
            if time.seconds(takeTail+takeHead) < 0.12 { risks[i].append("短接缝，听一下尾字") }
            if left.join?.kind == "emphasis" { risks[i].append("强调语气，核对呼吸") }
            guard enter < right.frames.upperBound else { throw MCPToolError("共帧短词，请合并并保留相邻原话。") }
            parts[j-1].frames = left.frames.lowerBound..<out
            parts[j].frames = enter..<right.frames.upperBound
        }

        for (index,block) in recipe.blocks.enumerated() {
            guard let intervals = recipe.fixed[block.segmentID] else { continue }
            let indexes = parts.indices.filter { parts[$0].index == index }
            guard intervals.count == indexes.count else { throw MCPToolError("stale：相邻原话的剪点已改变。") }
            for (k,r) in zip(indexes,intervals) { parts[k].frames = r }
        }
        for k in 1..<parts.count {
            let l = parts[k-1], r = parts[k]
            guard l.frames.overlaps(r.frames) else { continue }
            guard l.words.upperBound == r.words.lowerBound else { throw MCPToolError("共帧：两个切点重叠。") }
            let snapLeft = recipe.fixed[recipe.blocks[l.index].segmentID] != nil
            let snapRight = recipe.fixed[recipe.blocks[r.index].segmentID] != nil
            guard snapLeft != snapRight else { throw MCPToolError("locked_object：原来的接缝不能移动。") }
            let boundary = snapLeft ? l.frames.upperBound : r.frames.lowerBound
            guard boundary > l.frames.lowerBound, boundary < r.frames.upperBound else { throw MCPToolError("接缝过短。") }
            parts[k-1].frames = l.frames.lowerBound..<boundary
            parts[k].frames = boundary..<r.frames.upperBound
        }

        var target = p
        target.clips = []
        target.captionSplits = nil
        target.inPoint = nil; target.outPoint = nil; target.markers = nil
        target.exportName = nil; target.previousCaptions = nil
        target.magicHistory = nil; target.multicamGroups = nil
        target.timelineBreaks = nil
        target.contentStyles = p.contentStyles?.filter { !$0.key.contains("/") }
        var segments: [CutSegment] = [], offset = 0
        let retained = Set(parts.flatMap(\.words))
        for (i,block) in recipe.blocks.enumerated() {
            let blockParts = parts.filter { $0.index == i }
            let start = offset
            let candidate = try evidence.candidate(block.candidateID)
            let left = candidate.words.lowerBound, right = candidate.words.upperBound
            if blockParts.first?.words.lowerBound == left, evidence.needsContext(at:left),
               parts.last(where:{ $0.index == i-1 })?.words.upperBound != left {
                risks[i].append("可能从句中开始，听一下前文")
            }
            if blockParts.last?.words.upperBound == right, evidence.needsContext(at:right),
               parts.first(where:{ $0.index == i+1 })?.words.lowerBound != right {
                risks[i].append("原话还有下文，核对句尾")
            }
            var quotes = [String]()
            for piece in blockParts {
                let frames = piece.frames
                guard !frames.isEmpty, frames.clamped(to:bounds(piece)) == frames else {
                    throw MCPToolError("选段超出允许的入点、出点，请改选完整原话。")
                }
                // A rejected word sharing an output frame must not be smuggled into the result.
                for k in [piece.words.lowerBound-1, piece.words.upperBound] where words.indices.contains(k) {
                    if !retained.contains(k), time.interval(words[k]).overlaps(frames),
                       !CaptionText.isPunctuationOnly(words[k].text) {
                        // Contiguous ASR timestamps at a sentence boundary can touch the same frame.
                        // Match CaptionLayout's midpoint rule *only* at an outer, whole-candidate
                        // boundary. A deliberate word exclusion is always strict.
                        let c = try evidence.candidate(block.candidateID)
                        let before = k == piece.words.lowerBound - 1
                        let adjacent = before ? piece.words.lowerBound : piece.words.upperBound - 1
                        let boundary = before ? words[adjacent].start : words[adjacent].end
                        let edge = before ? words[k].end : words[k].start
                        let mid = (words[k].start+words[k].end)/2
                        guard !excluded.contains(k), words[adjacent].owner == words[k].owner,
                              (before ? c.words.lowerBound == adjacent : c.words.upperBound == adjacent+1),
                              abs(boundary-edge) < 0.000001,
                              time.interval(words[k]).clamped(to:frames).count == 1,
                              (before ? mid < time.seconds(frames.lowerBound) : mid >= time.seconds(frames.upperBound))
                        else { throw MCPToolError("共帧：这处和相邻字在同一帧，直接剪会切掉原话。已保留原内容，请点「原话」复听或换一句。") }
                        warnings.append("shared_sentence_edge")
                        risks[i].append(before ? "句首共帧，核对起音" : "句尾共帧，核对收音")
                    }
                }
                let lo = Double(frames.lowerBound)/p.fps, hi = Double(frames.upperBound)/p.fps
                if doc.assetID == nil {
                    for c in p.clips where c.start < hi-1e-7 && c.end > lo+1e-7 {
                        if p.isLocked(c.trackID) { throw MCPToolError("locked_object：选段含已锁定轨道。") }
                        if c.speed != 1 || c.isReversed || c.isFreeze || c.ramp != nil ||
                            (c.transitionIn.map({ abs(c.start-lo) < $0.duration || abs(c.start-hi) < $0.duration }) ?? false) {
                            throw MCPToolError("unsupported_mapping：含变速、反向、冻结或跨边界转场，请改选原速片段。")
                        }
                    }
                }
                let selection = ContentSelection(assetID: doc.assetID, start: lo, end: hi)
                let edit = try ContentEdit(p, selection: selection, at: p.duration + 1, frames: frames)
                let audible = Set(p.audioTracks.filter(p.isAudible).map(\.id))
                guard edit.clips.contains(where: { $0.kind == .audio && audible.contains($0.trackID) }) else {
                    throw MCPToolError("主声未启用，请检查静音和独听。")
                }
                for var c in edit.clips {
                    c.start = Double(offset)/p.fps + (c.start-edit.start)
                    if edit.sourceClipIDs.contains(c.id), audible.contains(c.trackID),
                       target.captions?.locked != true, target.captions?.retired != true,
                       evidence.speech?.bind(to:&c,fps:p.fps) == true, target.captions == nil {
                        target.captions = CaptionTrack()
                    }
                    target.clips.append(c)
                }
                if !edit.splits.isEmpty { target.captionSplits = (target.captionSplits ?? []) + edit.splits }
                quotes.append(doc.text(piece.words))
                offset += frames.count
            }
            let text = CaptionText.join(quotes)
            let intervals = blockParts.map(\.frames)
            if ["再说一遍","重来","重新说","再来一遍","说错了","重说","再录一遍"].contains(where:text.contains) {
                let locked = recipe.locked.contains(block.segmentID)
                risks[i].append(locked ? "锁定段仍有改口，复听后再决定是否保留" : "疑似改口，建议听完整重说")
                warnings.append(locked ? "locked_retake" : "possible_retake")
            }
            if !risks[i].isEmpty { warnings.append("review_segment_\(i+1)") }
            var change = previous == nil ? "new" : "replaced"
            if let old = previous?.segments.first(where: { $0.id == block.segmentID }),
               old.candidateID == block.candidateID, old.text == text, old.intervals == intervals {
                change = old.recordIn == start ? "unchanged" : "shifted_only"
            }
            if previous != nil && recipe.locked.contains(block.segmentID) && change != "unchanged" {
                throw MCPToolError("locked_object：此改法会移动锁定段，请选择等长内容。")
            }
            segments.append(.init(id: block.segmentID, candidateID: block.candidateID, text: text,
                                  recordIn: start, frames: offset-start, intervals: intervals, difference: change,
                                  risks: risks[i]))
        }
        guard Set(recipe.locked).isSubset(of: Set(segments.map(\.id))) else { throw MCPToolError("locked_object：不能移除锁定段。") }
        let full = segments.map(\.text).joined(separator:" ")
        for required in recipe.required where !includes([required],in:full) {
            throw MCPToolError("must_keep_missing：缺少必留原话「\(required.prefix(40))」。")
        }
        if offset > limit { warnings.append("duration_exceeded") }
        target.sanitize()
        guard time.frame(target.duration,.toNearestOrAwayFromZero) == offset else { throw MCPToolError("声画回读时长不一致。") }
        var pairs: [UUID:Int] = [:]
        func us(_ t: Double) -> Int64 { Int64((t*1e6).rounded()) }
        let members = target.clips.map { c -> Member in
            let track = target.track(c.trackID)
            if let pair = c.linkID, pairs[pair] == nil { pairs[pair] = pairs.count }
            return Member(track: c.trackID, asset: c.assetID, sourceUs: us(c.sourceStart), recordUs: us(c.start),
                          durationUs: us(c.duration), pair: c.linkID.flatMap { pairs[$0] },
                          hidden: track?.hidden ?? false, audible: track.map { target.isAudible($0) } ?? false)
        }
        let contract = Contract(source: evidence.resultSet, recipe: recipe, rate: time.rate,
                                layout: segments.map(\.intervals), total: offset, members: members)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let digest = CutHash.bytes(try encoder.encode(contract))
        return CutPlan(project: target, segments: segments, warnings: Array(Set(warnings)).sorted(),
                       digest: digest, total: offset, limit: limit)
    }
}
