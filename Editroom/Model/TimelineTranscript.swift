import AppKit

extension CaptionLayout {
    /// Group across cuts for display only. Every member keeps its own source clock,
    /// correction and occurrence key for editing, translation and review.
    static func joinedBlocks(_ rows:[CaptionBlock],in p:Project,style:CaptionStyle) -> [CaptionBlock] {
        guard rows.count > 1 else { return rows }
        let current = Set(p.clips.compactMap { $0.continuousCaptions == true ? $0.id : nil })
        guard !current.isEmpty else { return rows }
        var output:[CaptionBlock] = []
        let point = CGFloat(style.size) * CGFloat(min(p.width,p.height))/1080
        let font = style.fontName.flatMap { NSFont(name:$0,size:point) } ??
            NSFont.systemFont(ofSize:point,weight:style.isBold ? .heavy : .medium)
        let attributes:[NSAttributedString.Key:Any] = [.font:font,.kern:point*(style.tracking ?? 0)/100]
        let limit = CGFloat(p.width)*0.86 - point*(style.background ? 0.65 : 0.23)
        for row in rows {
            guard let prev = output.last, let left = prev.words.last, let right = row.words.first,
                  current.contains(prev.clipID), current.contains(row.clipID),
                  prev.usesProseSpacing, row.usesProseSpacing,
                  !prev.stopAfter, !row.stopBefore, (prev.members.last ?? prev).clipID != row.clipID,
                  (prev.members.last ?? prev).assetID != row.assetID || right.source > left.source,
                  left.speaker == nil || right.speaker == nil || left.speaker == right.speaker,
                  right.start - (left.spokenEnd ?? left.end) <= 0.32,
                  row.end - prev.start <= 5.5 else { output.append(row); continue }
            let text = CaptionText.join([prev.text,row.text],prose:true)
            if prev.text.count > 6, row.text.count > 5 {
                let boundary = CaptionLanguage.Joint([.init(start:left.start,end:left.end,text:prev.text),
                                                      .init(start:right.start,end:right.end,text:row.text)],1)
                if !boundary.depends && !boundary.unfinished && (boundary.predicateStart || boundary.launch || CaptionText.endsClause(prev.text)) { output.append(row); continue }
            }
            let tinyTail = min(prev.text.count,row.text.count) <= 2
            let capacity = min(limit,point*(CaptionLanguage.chinese(text) ? (tinyTail ? 18 : 16) : 22))
            guard (text as NSString).size(withAttributes:attributes).width <= capacity else {
                output.append(row); continue
            }
            var merged = prev
            merged.members = prev.parts + [row]
            merged.words += row.words
            merged.end = row.end
            merged.stopAfter = row.stopAfter
            merged.handEdited = prev.handEdited || row.handEdited
            merged.estimated = prev.estimated || row.estimated
            merged.review = prev.review ?? row.review
            output[output.count-1] = merged
        }
        return output
    }
}

/// A display row has no independent transcript. Match unchanged characters in
/// order and keep each replacement inside the *removed* range. Never shift
/// overflow characters onto the next unchanged recording.
struct CaptionEditMap {
    var values:[String]
    var local:Set<Int> = []

    init(_ parts:[CaptionBlock],_ text:String) {
        var owners:[Int] = [], base:[Character] = []
        for (index,part) in parts.enumerated() {
            if index > 0 && CaptionText.proseSpace(parts[index-1].text,part.text) {
                base.append(" "); owners.append(index)
            }
            for char in part.text { base.append(char); owners.append(index) }
        }
        values = Array(repeating:"",count:parts.count)
        guard !owners.isEmpty else { return }
        let current = Array(text)
        let removed:Set<Int>, added:Set<Int>
        if base.count+current.count <= 2400 {
            let delta = current.difference(from:base)
            removed = Set(delta.removals.compactMap { if case .remove(let i,_,_) = $0 { return i }; return nil })
            added = Set(delta.insertions.compactMap { if case .insert(let i,_,_) = $0 { return i }; return nil })
        } else {
            removed = Set(base.indices); added = Set(current.indices)
        }
        var a = 0, b = 0
        while a < base.count || b < current.count {
            let start = a, first = b
            while removed.contains(a) { a += 1 }
            while added.contains(b) { b += 1 }
            if start != a || first != b {
                let lo = owners[min(start,owners.count-1)], hi = owners[min(owners.count-1,max(start,a-1))]
                if start == a {
                    if start == 0 || start == owners.count || owners[start-1] != lo { local.insert(lo) }
                } else if lo != hi || (start > 0 && owners[start-1] != lo && base[start-1] == base[a-1]) ||
                            (a < owners.count && owners[a] != hi && base[start] == base[a]) {
                    local.formUnion(lo...hi)
                }
                for j in first..<b {
                    let owner = lo + (j-first)*(hi-lo+1)/(b-first)
                    values[owner].append(current[j])
                }
            }
            if a < base.count && b < current.count {
                values[owners[a]].append(current[b])
                a += 1; b += 1
            }
        }
        values = values.map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }
    }
}

extension Project {
    mutating func reviseCombined(_ b:CaptionBlock,to text:String) {
        let clean = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !clean.isEmpty else {
            for row in b.members { changeCue(row) { $0.hidden = true } }
            return
        }
        let edit = CaptionEditMap(b.members,clean)
        for (i,row) in b.members.enumerated() where edit.values[i] != row.text {
            changeCue(row) { cue in
                if edit.local.contains(i) { cue.mixOnly = true }
                if edit.values[i].isEmpty {
                    // Removing a filler inside a larger sentence is a text edit.
                    if let range = cue.displayedPart(row) {
                        for j in range { cue.words[j].text = "" }
                        cue.edited = true
                    }
                } else { cue.revise(edit.values[i],in:row) }
            }
        }
    }

    mutating func splitCombined(_ b:CaptionBlock,value:String,caret:Int) throws -> String {
        let values = CaptionEditMap(b.members,value).values
        var position = 0
        for (i,row) in b.members.enumerated() {
            if i > 0 {
                let spacer = CaptionText.proseSpace(values[i-1],values[i]) ? 1 : 0
                if (position...position+spacer).contains(caret) {
                    changeCue(b.members[i-1]) { $0.breakAfter = true }
                    changeCue(row) { $0.breakBefore = true }
                    return row.id
                }
                position += spacer
            }
            if position < caret && caret < position+values[i].count {
                return try splitCue(row,value:values[i],caret:caret-position)
            }
            position += values[i].count
        }
        throw MCPToolError(ui("请在字幕中间换行。","Split inside the caption."))
    }
}

extension Project {
    /// Run on changed cut neighbourhoods, never during playback or on document open.
    /// Repartition only automatic occurrence rows. The backing take, original words,
    /// edits, pending reviews and translations retain their source anchors.
    mutating func reflowCaptionCuts(_ changed:Set<UUID>) {
        guard !changed.isEmpty, let lane = captions, !lane.locked, lane.retired != true else { return }
        let pending = Set((recognitionReviews ?? []).map(\.clipID))
        let audible = Set(audioTracks.filter(isAudible).map(\.id))
        let order = clips.indices.filter {
            let c = clips[$0]
            return c.continuousCaptions == true && c.captioned == true && c.playsSource &&
                !c.playsBackwards && audible.contains(c.trackID)
        }.sorted { clips[$0].start < clips[$1].start }
        let canvas = CGSize(width:width,height:height)
        func editable(_ clip:Clip, _ cue:SpeechCue) -> Bool {
            !pending.contains(clip.id) && !isLocked(clip.trackID) && clip.captionDubs?.isEmpty != false &&
                !cue.protectedChange && cue.hold == nil && cue.breakBefore != true && cue.breakAfter != true &&
                cue.estimated != true && cue.review != "conflict" && cue.review != "mix"
        }
        func indices(_ clip:Clip,_ cue:SpeechCue) -> [Int] {
            cue.words.indices.filter { clip.includesCaptionWord(cue.words[$0],sourceEnd:clip.sourceStart+clip.sourceLength,fps:fps) }
        }
        func clock(_ clip:Clip, _ t:Double) -> Double {
            max(clip.start,min(clip.end,clip.start+clip.timelineSpan(from:clip.sourceStart,to:t)))
        }
        for (a,b) in zip(order,order.dropFirst()) {
            let l = clips[a], r = clips[b]
            guard changed.contains(l.id) || changed.contains(r.id),
                  r.start >= l.end-0.00001, r.start-l.end <= 0.32,
                  let left = l.captionSheet,let right = r.captionSheet,
                  let i = left.lastIndex(where:{ $0.from < l.sourceStart+l.sourceLength && $0.until > l.sourceStart }),
                  let j = right.firstIndex(where:{ $0.from < r.sourceStart+r.sourceLength && $0.until > r.sourceStart }),
                  editable(l,left[i]),editable(r,right[j]),
                  left[i].suppressPunctuation && right[j].suppressPunctuation else { continue }
            let li = indices(l,left[i]), ri = indices(r,right[j])
            guard let last = li.last,let first = ri.first else { continue }
            let tail = left[i].words[last], head = right[j].words[first]
            guard CaptionLanguage.sameSpeaker(tail,head), l.assetID != r.assetID || tail.start < head.start,
                  clock(r,head.start)-clock(l,tail.end) <= 0.32,
                  !CaptionText.endsSentence(left[i].canonical) ||
                    left[i].softTerminal(assetEnd:asset(l.assetID)?.duration,audibleEnd:l.sourceStart+l.sourceLength) else { continue }
            var stream:[Transcript.Word] = []
            for (clip,cue,visible) in [(l,left[i],li),(r,right[j],ri)] {
                for k in visible {
                    var w = cue.words[k]
                    w.start = clock(clip,w.start)
                    w.end = clock(clip,w.end)
                    stream.append(w)
                }
            }
            // Ignore the synthetic end of the original recording for scoring only.
            if stream[li.count-1].text.hasSuffix("。") { stream[li.count-1].text.removeLast() }
            guard stream.allSatisfy({ !$0.text.isEmpty && $0.end > $0.start }),
                  stream.count <= 128 else { continue }
            let layout = SpeechSegmentation.layout(stream,reference:CaptionReference(),style:lane.style,size:canvas)
            var offset = 0
            var seams = Set<Int>()
            for cue in layout.dropLast() { offset += cue.words.count; seams.insert(offset) }
            // Only move a seam when the new cue actually spans the cut. Never
            // manufacture partial display IDs or split the same source word twice.
            guard !seams.contains(li.count), !seams.isEmpty else { continue }
            // A display veto (style, duration, colour track, terminal) must not leave
            // two isolated fragments where a merged row was intended.
            let beforeLeft = clips[a].captionSheet, beforeRight = clips[b].captionSheet
            for (index,cueIndex,visible,base) in [(a,i,li,0),(b,j,ri,li.count)] {
                let cuts = visible.indices.dropFirst().filter { seams.contains(base+$0) }.map { visible[$0] }
                guard !cuts.isEmpty, var sheet = clips[index].captionSheet else { continue }
                let original = sheet[cueIndex]
                var start = 0, replacement:[SpeechCue] = []
                for end in cuts+[original.words.count] {
                    var part = original
                    part.words = Array(original.words[start..<end])
                    if start > 0 { part.id = UUID().uuidString }
                    replacement.append(part)
                    start = end
                }
                sheet.replaceSubrange(cueIndex...cueIndex,with:replacement)
                clips[index].captionSheet = sheet
            }
            var pair = self
            pair.clips = [clips[a],clips[b]]
            let projected = CaptionLayout.blocks(pair) { _ in nil }
            if !projected.contains(where: { $0.members.count == 2 }) {
                clips[a].captionSheet = beforeLeft
                clips[b].captionSheet = beforeRight
            }
        }
    }
}
