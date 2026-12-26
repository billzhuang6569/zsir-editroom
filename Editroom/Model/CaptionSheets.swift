import Foundation

/// An occurrence-scoped, source-timed reading unit. The list of original words and
/// the immutable recognition take stay available even after a display-only deletion.
struct SpeechCue: Codable, Hashable, Identifiable {
    var id = UUID().uuidString
    var words: [Transcript.Word]
    var suppressPunctuation = false
    var hidden: Bool?
    var edited: Bool?
    var manualBreak: Bool?
    var estimated: Bool?
    var review: String?
    /// The left cue keeps its ID on split. Older translations still refer to
    /// the original unit, newer ones may explicitly address each half.
    var splitFrom: String?
    var references: [String]?
    var originalText: String?
    var proposal: CaptionProposal?
    /// Source-clock limit set by a human. Never use the display tail as evidence.
    var hold: Double?
    /// Speech introduced by a composite recognition pass or an ambiguous multi-source rewrite.
    var mixOnly:Bool?
    /// Hard joins/splits belong to this edit, not to the shared source text.
    var breakBefore:Bool?
    var breakAfter:Bool?
    var canonical: String { CaptionText.join(words.map(\.text),prose:true) }
    var shown: String { suppressPunctuation ? CaptionLanguage.screen(canonical) : canonical }
    // A trimmed sheet's last row isn't necessarily the end of the recording.
    func softTerminal(assetEnd:Double?, audibleEnd:Double) -> Bool {
        guard suppressPunctuation, !protectedChange, canonical.last == "。" else { return false }
        return until > audibleEnd + 0.001 || assetEnd.map { abs($0-until) <= 0.32 } == true
    }
    var from: Double { words.first?.start ?? 0 }
    var until: Double { words.last?.end ?? from }

    /// A blade/trim can leave a cue with inaudible words before and after
    /// the displayed text. Never realign a correction to those hidden words.
    func displayedPart(_ block:CaptionBlock) -> Range<Int>? {
        let anchors = Set(block.covered)
        guard let first = words.firstIndex(where:{ anchors.contains($0.start) }),
              let last = words.lastIndex(where:{ anchors.contains($0.start) }) else { return nil }
        return first..<(last+1)
    }

    mutating func revise(_ value:String,in block:CaptionBlock) {
        guard let bounds = displayedPart(block) else { return }
        if bounds == words.indices { revise(value);return }
        let before = words[..<bounds.lowerBound], after = words[bounds.upperBound...]
        words = Array(words[bounds])
        revise(value)
        words = Array(before) + words + Array(after)
    }

    /// Preserve punctuation at unchanged word boundaries, as well as the original
    /// word clock. Punctuation deleted by the screen policy is never a deletion
    /// from the manuscript. Assign replacement glyphs to nearby original words.
    mutating func revise(_ input:String) {
        let value = input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !value.isEmpty else { hidden = true; return }
        guard value != shown, !words.isEmpty else { return }
        hidden = nil
        edited = true
        // A duplicated Chinese sheet may subsequently become an English track.
        // Keep explicit English punctuation when the entire cue is rewritten.
        if suppressPunctuation && !CaptionLanguage.chinese(value) &&
            value.unicodeScalars.contains(where: { $0.isASCII && CharacterSet.letters.contains($0) }) {
            suppressPunctuation = false
        }
        var owners:[Int] = [], prior:[Character] = [], extras:[Int:[Character]] = [:]
        for (index,word) in words.enumerated() {
            if index > 0 && CaptionText.proseSpace(words[index-1].text,word.text) {
                prior.append(" "); owners.append(index)
            }
            let chars = Array(word.text)
            for (k,c) in chars.enumerated() {
                if suppressPunctuation && CaptionLanguage.isDecoration(chars,k) {
                    extras[prior.count,default:[]].append(c)
                } else { prior.append(c); owners.append(index) }
            }
        }
        let actual = Array(value)
        let removed: Set<Int>, added:Set<Int>
        if prior.count+actual.count <= 1200 {
            let delta = actual.difference(from:prior)
            removed = Set(delta.removals.compactMap { if case .remove(let i,_,_) = $0 { return i }; return nil })
            added = Set(delta.insertions.compactMap { if case .insert(let i,_,_) = $0 { return i }; return nil })
        } else {
            removed = Set(prior.indices); added = Set(actual.indices)
        }
        var i = 0, fragments = Array(repeating:"",count:words.count)
        var replacementOwner:Int?
        for j in actual.indices {
            let anchor = i
            if !added.contains(j) { replacementOwner = nil }
            else if removed.contains(i), !owners.isEmpty { replacementOwner = owners[i] }
            if !added.contains(j) { while removed.contains(i) { i += 1 } }
            // An expansion belongs to the last word being replaced. Don't
            // push its trailing characters onto the next unchanged word.
            let index = replacementOwner ?? (owners.isEmpty ? 0 : owners[min(i,owners.count-1)])
            if prior.isEmpty || !added.contains(j) {
                if let signs = extras[i], !signs.contains(actual[j]), i < prior.count {
                    fragments[max(0,index-1)].append(contentsOf:signs)
                }
            }
            fragments[index].append(actual[j])
            if !added.contains(j) { i += 1 } else if removed.contains(anchor) { i += 1 }
        }
        if let signs = extras[prior.count], actual.last.map({ !"，。！？!?.".contains($0) }) != false {
            let j = fragments.lastIndex(where:{!$0.trimmingCharacters(in:.whitespaces).isEmpty}) ?? 0
            fragments[j].append(contentsOf:signs)
        }
        for index in words.indices { words[index].text = fragments[index].trimmingCharacters(in:.whitespaces) }
        // Exact round-trip wins over an uncertain many-to-one mapping.
        if shown != (suppressPunctuation ? CaptionLanguage.screen(value) : value) {
            let suffix = suppressPunctuation ? String(extras[prior.count] ?? []) : ""
            for k in words.indices { words[k].text = k == 0 ? value + suffix : "" }
        }
    }
}

extension Project {
    var captionTracks:[CaptionTrack] {
        var list = ([captions].compactMap { $0 } + (captionAlternates ?? [])).filter { $0.retired != true }
        if let order = captionOrder {
            list.sort { (order.firstIndex(of:$0.id) ?? .max) < (order.firstIndex(of:$1.id) ?? .max) }
        }
        return list
    }
    func captionTrack(_ id:UUID) -> CaptionTrack? {
        captions?.id == id ? captions : captionAlternates?.first { $0.id == id }
    }
    mutating func editTrack(_ id:UUID, _ edit:(inout CaptionTrack)->Void) {
        if captions?.id == id { edit(&captions!); return }
        guard let i = captionAlternates?.firstIndex(where:{$0.id == id}) else { return }
        edit(&captionAlternates![i])
    }
    mutating func discardTrack(_ id:UUID) {
        guard let track = captionTrack(id), !track.locked else { return }
        if track.role == .original {
            // Keep source terms, corrections and transcript references recoverable.
            captions?.retired = true
        } else {
            captionAlternates?.removeAll { $0.id == id }
            if captionAlternates?.isEmpty == true { captionAlternates = nil }
            for i in clips.indices {
                clips[i].captionDubs?[id] = nil
                if clips[i].captionDubs?.isEmpty == true { clips[i].captionDubs = nil }
            }
        }
        captionOrder?.removeAll { $0 == id }
    }

    func sheet(_ index:Int, track:UUID) -> [SpeechCue]? {
        track == captions?.id ? clips[index].captionSheet : clips[index].captionDubs?[track]
    }
    mutating func setSheet(_ cues:[SpeechCue], index:Int, track:UUID) {
        if track == captions?.id { clips[index].captionSheet = cues }
        else {
            if clips[index].captionDubs == nil { clips[index].captionDubs = [:] }
            clips[index].captionDubs?[track] = cues
        }
    }
    @discardableResult mutating func changeCue(_ block:CaptionBlock,_ update:(inout SpeechCue)->Void) -> Bool {
        guard let track = block.trackID, let key = block.cueKey else { return false }
        // A stale 46B address must never fall through to the asset-wide legacy editor.
        guard let i = index(of:block.clipID), var cues = sheet(i,track:track) else {
            return track != captions?.id || !key.hasPrefix("legacy-")
        }
        guard captionTrack(track)?.locked == false, let j = cues.firstIndex(where:{$0.id == key}) else { return true }
        update(&cues[j])
        setSheet(cues,index:i,track:track)
        return true
    }

    /// Freeze legacy segmentation once a user edits or translates it. Never reflow
    /// neighbouring rows, including rows from a second occurrence of the same file.
    mutating func materialize(_ rows:[CaptionBlock], limit:UUID? = nil) {
        guard let track = captions else { return }
        let grouped = Dictionary(grouping:rows.flatMap(\.parts).filter { $0.trackID == track.id && (limit == nil || $0.clipID == limit) },by:\.clipID)
        for (clipID,blocks) in grouped {
            guard let i = index(of:clipID), clips[i].captionSheet == nil else { continue }
            let c = clips[i]
            clips[i].captionSheet = blocks.compactMap { b in
                let words = b.words.map { w in
                    Transcript.Word(start:w.source,end:max(w.source+0.00001,c.sourceTime(at:w.spokenEnd ?? w.end)),text:w.text,identityUs:w.identityUs,speaker:w.speaker)
                }
                guard let key = b.cueKey, !words.isEmpty else { return nil }
                return SpeechCue(id:key,words:words,hold:c.sourceTime(at:b.end))
            }
        }
    }

    /// The old key remains on the left. A separate key is allocated only for the
    /// inserted row. Splitting inside a token estimates display time only.
    mutating func splitCue(_ b:CaptionBlock, value:String, caret:Int) throws -> String {
        if !b.members.isEmpty { return try splitCombined(b,value:value,caret:caret) }
        guard let track = b.trackID, let key = b.cueKey, let i = index(of:b.clipID),
              captionTrack(track)?.locked == false, !isLocked(clips[i].trackID),
              var rows = sheet(i,track:track), let j = rows.firstIndex(where:{$0.id == key}) else {
            throw MCPToolError(ui("字幕已变化或锁定。","Caption changed or locked."))
        }
        let c = clips[i]
        let leftText = String(value.prefix(max(0,caret))).trimmingCharacters(in:.whitespacesAndNewlines)
        let rightText = String(value.dropFirst(max(0,caret))).trimmingCharacters(in:.whitespacesAndNewlines)
        guard !leftText.isEmpty, !rightText.isEmpty, b.end-b.start >= 2/fps-0.000001 else {
            throw MCPToolError(ui("至少需要两帧，请先调整字幕时长。","Allow at least two frames before splitting."))
        }
        // A new manual break explicitly keeps the current version of this range.
        if let head = rows.firstIndex(where: { $0.proposal?.keys.contains(key) == true }) { rows[head].proposal = nil }
        var left = rows[j]
        guard let visible = left.displayedPart(b) else { throw MCPToolError(ui("字幕已变化。","Caption changed.")) }
        let prefix = Array(left.words[..<visible.lowerBound]), suffix = Array(left.words[visible.upperBound...])
        left.words = Array(left.words[visible])
        left.revise(value)
        let first = left.from, last = left.until
        let ratio = Double(leftText.count)/Double(leftText.count + rightText.count)
        var boundary:Int?
        for k in left.words.indices.dropFirst() {
            let text = CaptionText.join(left.words[..<k].map(\.text),prose:true)
            if (left.suppressPunctuation ? CaptionLanguage.screen(text) : text) == leftText { boundary = k; break }
        }
        // An ASR token may contain many characters. Split only that token,
        // not all words in the row. Preserve surrounding punctuation and IDs.
        var inside:(index:Int,prefix:String,suffix:String,time:Double)?
        if boundary == nil {
            for k in left.words.indices {
                let word = left.words[k]
                let chars = Array(word.text)
                guard chars.count > 1,chars.count < 1200 else { continue }
                let before = left.words[..<k].map(\.text)
                let through = CaptionText.join(before+[word.text],prose:true)
                if (left.suppressPunctuation ? CaptionLanguage.screen(through) : through).count <= leftText.count { continue }
                for j in 1..<chars.count {
                    let a = String(chars[..<j]),b = String(chars[j...])
                    let text = CaptionText.join(before+[a],prose:true)
                    let shown = left.suppressPunctuation ? CaptionLanguage.screen(text) : text
                    guard shown == leftText else { continue }
                    let remain = CaptionText.join([b]+left.words[(k+1)...].map(\.text),prose:true)
                    guard (left.suppressPunctuation ? CaptionLanguage.screen(remain) : remain) == rightText else { continue }
                    let fraction = Double(j)/Double(chars.count)
                    inside = (k,a,b,word.start+fraction*(word.end-word.start))
                    break
                }
                break
            }
        }
        let target = boundary.map { left.words[$0].start } ?? inside?.time
        let ideal = target.map { c.start + c.timelineSpan(from:c.sourceStart,to:$0) } ??
            (b.start + (min(b.end,c.start+c.timelineSpan(from:c.sourceStart,to:last))-b.start)*ratio)
        let cut = min(b.end-1/fps,max(b.start+1/fps,ideal))
        let splitTime = c.sourceTime(at:cut)
        var right = left
        right.id = UUID().uuidString
        if track == captions?.id { right.splitFrom = key }
        right.hold = c.sourceTime(at:b.end)
        left.hold = splitTime
        if let k = boundary, abs(ideal-cut) < 0.00001 {
            right.words = Array(left.words[k...])
            left.words = Array(left.words[..<k])
        } else if let inner = inside, splitTime > left.words[inner.index].start,
                  splitTime < left.words[inner.index].end {
            let k = inner.index
            var before = left.words[k]
            before.identityUs = before.identityUs ?? before.sourceUs
            var after = before
            before.text = inner.prefix; before.end = splitTime
            after.text = inner.suffix; after.start = splitTime
            right.words = [after]+Array(left.words[(k+1)...])
            left.words = Array(left.words[..<k])+[before]
            left.estimated = true; right.estimated = true
        } else {
            let suffix = left.suppressPunctuation ? String(left.canonical.reversed().prefix(while:{ "。！？；，".contains($0) }).reversed()) : ""
            let original = left.words.first?.identityUs
            left.words = [.init(start:first,end:splitTime,text:leftText,identityUs:original,uncertainSource:true)]
            right.words = [.init(start:splitTime,end:max(splitTime + 0.00001,last),text:rightText+suffix,uncertainSource:true)]
            left.estimated = true; right.estimated = true
        }
        left.words = prefix+left.words
        right.words += suffix
        left.manualBreak = true; right.manualBreak = true
        left.breakAfter = true; right.breakBefore = true
        rows[j] = left
        rows.insert(right,at:j+1)
        setSheet(rows,index:i,track:track)
        return "\(track.uuidString)/\(b.clipID.uuidString)/\(right.id)"
    }

    /// Check the meaning of a locked row as well as its timing on the timeline.
    func preservesCaptionLocks(comparedTo old:Project, permitUnlock:Bool = false) -> Bool {
        for track in old.captionTracks where track.locked {
            guard var next = captionTrack(track.id) else { return false }
            if permitUnlock { next.frozen = track.frozen }
            guard next == track else { return false }
            if track.role == .original && (captionFixes != old.captionFixes || captionSplits != old.captionSplits) { return false }
            let applies:(Clip)->Bool = { track.role == .original ? $0.captioned == true : $0.captionDubs?[track.id] != nil }
            let before = old.clips.filter(applies), after = clips.filter(applies)
            guard before.count == after.count else { return false }
            for (a,b) in zip(before,after) {
                if a.id != b.id || a.assetID != b.assetID || a.start != b.start || a.duration != b.duration ||
                    a.sourceStart != b.sourceStart || a.sourceLength != b.sourceLength || a.speed != b.speed ||
                    a.playsBackwards != b.playsBackwards { return false }
                if track.role == .original {
                    if a.captionTake != b.captionTake || a.captionSheet != b.captionSheet { return false }
                } else if a.captionDubs?[track.id] != b.captionDubs?[track.id] { return false }
            }
        }
        return true
    }
}

extension Clip {
    /// A retime snaps the clip duration to a whole project frame. At either
    /// edge the result may just touch a word from the neighbouring take.
    /// Suppress only clipped fragments within that rounding error. Keep short
    /// complete words, and give an exact tie to the side containing the midpoint.
    func includesCaptionWord(_ word: Transcript.Word, sourceEnd: Double, fps: Double) -> Bool {
        let lo = max(sourceStart,word.start), hi = min(sourceEnd,word.end)
        guard hi > lo else { return false }
        if lo == word.start && hi == word.end { return true }
        let mid = word.start + (word.end-word.start)/2
        if mid >= sourceStart && mid < sourceEnd { return true }
        return timelineSpan(from:lo,to:hi)*fps > 0.5 + 1e-7
    }
}

extension CaptionLayout {
    /// The default projection is the original caption track. Document and translated
    /// projections are explicit so a hidden/translated track can never replace evidence.
    static func blocks(_ p:Project, track:UUID? = nil, manuscript:Bool = false, joined:Bool = true,
                       transcript:(MediaAsset)->Transcript?) -> [CaptionBlock] {
        let id = track ?? p.captions?.id
        guard let id, let lane = p.captionTrack(id), manuscript || lane.retired != true else { return [] }
        let primary = lane.role == .original
        var out:[CaptionBlock] = []
        if primary {
            var ordinals:[UUID:Int] = [:]
            for var block in legacyBlocks(p,transcript:transcript) {
                let index = ordinals[block.clipID,default:0]
                ordinals[block.clipID] = index+1
                block.trackID = id
                block.cueKey = "legacy-\((block.correctionID ?? block.assetID).uuidString)-\(index)"
                out.append(block)
            }
        }
        let heard = Set(p.audioTracks.filter(p.isAudible).map(\.id))
        let linked = p.clips.filter { $0.kind == .audio && $0.captioned == true && $0.playsSource && !$0.playsBackwards && heard.contains($0.trackID) }
        let excluded = primary ? overlappingSpeech(linked,fps:p.fps) : [:]
        var splitAtStart = Set<UUID>(), splitAtEnd = Set<UUID>()
        for track in Dictionary(grouping:linked,by:\.trackID).values {
            let sorted = track.sorted { $0.start < $1.start }
            for (left,right) in zip(sorted,sorted.dropFirst()) where left.assetID == right.assetID &&
                abs(left.end-right.start) < 1e-6 && abs(left.sourceStart+left.sourceLength-right.sourceStart) < 1e-6 {
                splitAtEnd.insert(left.id)
                splitAtStart.insert(right.id)
            }
        }
        for (index,c) in p.clips.enumerated() where c.kind == .audio && c.playsSource && !c.playsBackwards {
            if !heard.contains(c.trackID) { continue }
            guard let asset = c.assetID, let cues = p.sheet(index,track:id), !cues.isEmpty,
                  !primary || c.captioned == true else { continue }
            let first = c.sourceStart, end = first + c.sourceLength
            let assetEnd = p.asset(asset)?.duration
            let at = { (t:Double) in max(c.start,min(c.end,c.start+c.timelineSpan(from:first,to:t))) }
            let source = lane.role == .translation ? SpeechCue.sourceGroups(c.captionSheet ?? [],for:cues) : [:]
            for cue in cues where manuscript || cue.hidden != true {
                var words:[CaptionBlock.Word] = []
                guard cue.until > first && cue.from < end else { continue }
                var firstWord:Double?, lastWord:Double?
                for token in cue.words where c.includesCaptionWord(token,sourceEnd:end,fps:p.fps) {
                    if excluded[c.id]?.contains(token.start) == true { continue }
                    // A blade through a word must never print it on both sides.
                    let middle = token.start+(token.end-token.start)/2
                    if splitAtEnd.contains(c.id) && middle >= end || splitAtStart.contains(c.id) && middle < first { continue }
                    let t = manuscript || !cue.suppressPunctuation ? token.text : CaptionLanguage.screen(token.text)
                    let a = at(token.start), b = at(token.end)
                    guard b > a else { continue }
                    if firstWord == nil { firstWord = max(first,token.start) }
                    lastWord = token.end
                    if t.isEmpty {
                        if let k = words.indices.last {
                            words[k].end = max(words[k].end,b)
                            words[k].covers.append(token.start)
                        }
                        continue
                    }
                    words.append(.init(start:a,end:b,text:t,source:token.start,covers:[token.start],
                                       spokenEnd:b,identityUs:token.identityUs,speaker:token.speaker))
                }
                guard !words.isEmpty, let firstWord, let lastWord else { continue }
                let start = at(firstWord)
                // Default reading padding, explicit user holds and translated
                // holds all scale with the underlying speech, including ramps.
                let tail = at(cue.hold ?? max(lastWord+0.16,firstWord+0.93))
                var reason = cue.proposal == nil ? cue.review : "conflict"
                if lane.role == .translation, let refs = cue.references {
                    let originals = refs.flatMap { source[$0] ?? [] }
                    if refs.isEmpty || refs.contains(where:{ source[$0]?.first?.id != $0 }) ||
                        originals.contains(where:{ $0.hidden == true }) { reason = "orphan" }
                    else if CaptionLanguage.meaning(originals.map(\.canonical).joined()) != cue.originalText {
                        reason = cue.edited == true ? "edited-source" : "changed-source"
                    }
                }
                var block = CaptionBlock(trackID:id,cueKey:cue.id,review:reason,handEdited:cue.edited == true,
                    estimated:cue.estimated == true,clipID:c.id,assetID:asset,start:start,end:min(c.end,tail),
                    words:words,correctionID:primary ? c.captionTake?.id : nil)
                block.stopBefore = cue.breakBefore == true || cue.proposal != nil
                // An automatic period at the end of an ASR job is not a user break.
                // Keep questions, exclamations, and explicit or edited punctuation.
                let softEnd = primary && cue.softTerminal(assetEnd:assetEnd,audibleEnd:end)
                block.stopAfter = cue.breakAfter == true || cue.proposal != nil ||
                    (CaptionText.endsSentence(cue.canonical) && !softEnd)
                out.append(block)
            }
        }
        out.sort { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }
        for i in out.indices.dropLast() where out[i].end > out[i+1].start {
            out[i].end = out[i+1].start
        }
        let visible = out.filter { $0.end > $0.start }
        return primary && !manuscript && joined ? joinedBlocks(visible,in:p,style:lane.style) : visible
    }
}

extension Project {
    /// A legacy manual split request must affect the same sheet the user sees.
    /// Never silently discard a displayed correction to replace its boundaries.
    mutating func applyManualBoundaries(_ requested:[CaptionSplit],targets:Set<UUID>,replace:Bool) throws {
        for i in clips.indices where targets.contains(clips[i].id) {
            guard let sheet = clips[i].captionSheet,!sheet.isEmpty else { continue }
            let proposed = requested.filter { $0.clipID == clips[i].id }
            let words = sheet.flatMap(\.words)
            guard !words.isEmpty else { throw MCPToolError("no_timed_words") }
            if sheet.contains(where:{$0.hidden == true || $0.edited == true || $0.estimated == true}) {
                throw MCPToolError("manual_corrections_present")
            }
            var cuts = Set<Int>()
            for b in proposed {
                let match = words.indices.filter { abs(words[$0].start-b.afterSource)<0.00051 }
                guard match.count == 1,let k = match.first,k < words.count-1 else { throw MCPToolError("invalid_word_boundary") }
                cuts.insert(k+1)
            }
            if !replace {
                var offset = 0
                for cue in sheet { offset += cue.words.count;cuts.insert(offset) }
            }
            cuts.insert(words.count)
            var begin = 0, result = [SpeechCue]()
            for end in cuts.sorted() where end > begin {
                guard words[end-1].end-words[begin].start < 30 || end-begin == 1 else { throw MCPToolError("incomplete_boundaries") }
                var cue = SpeechCue(words:Array(words[begin..<end]),suppressPunctuation:sheet[0].suppressPunctuation,manualBreak:true)
                if let same = sheet.first(where:{$0.from == cue.from}) { cue.id = same.id }
                result.append(cue)
                begin = end
            }
            clips[i].captionSheet = result
        }
    }
}


extension SpeechCue {
    /// Resolve a manual split by lineage within this clip, never by matching text.
    /// A newer translation that already addresses both parts takes precedence.
    static func sourceGroups(_ source:[SpeechCue],for translations:[SpeechCue]) -> [String:[SpeechCue]] {
        let addressed = Set(translations.flatMap { $0.references ?? [] })
        var owners = [String:String](), groups = [String:[SpeechCue]]()
        // New right-hand rows are always after their parent, even on repeated splits.
        for cue in source {
            let key = addressed.contains(cue.id) ? cue.id : (cue.splitFrom.flatMap { owners[$0] } ?? cue.id)
            owners[cue.id] = key
            groups[key,default:[]].append(cue)
        }
        return groups
    }
}

struct CaptionReadiness {
    var missing = 0
    var changed = 0
    var manual = 0
    var conflicts = 0
    init(_ rows:[CaptionBlock]) {
        for row in rows {
            switch row.review {
            case "orphan":missing += 1
            case "changed-source":changed += 1
            case "edited-source":manual += 1
            case "conflict":conflicts += 1
            default:break
            }
        }
    }
    var warning:String? {
        var issues = [String]()
        if missing > 0 { issues.append(ui("\(missing) 条译文已失去原句","\(missing) translations lack a source")) }
        if changed > 0 { issues.append(ui("\(changed) 条译文待更新","\(changed) translations need updating")) }
        if manual > 0 { issues.append(ui("\(manual) 条手改译文待核对","\(manual) manual translations need review")) }
        if conflicts > 0 { issues.append(ui("\(conflicts) 条识别差异待确认","\(conflicts) recognition conflicts")) }
        return issues.isEmpty ? nil : issues.joined(separator:" · ")
    }
    func requireSource(_ name:String) throws {
        guard missing == 0 else {
            throw MCPToolError(ui("「\(name)」有 \(missing) 条译文已失去原句。请先恢复原句、保留为独立文字，或在导出时排除此轨。",
                                 "\(name) has \(missing) unlinked captions. Restore the source, keep them as independent text or exclude this track."))
        }
    }
}
