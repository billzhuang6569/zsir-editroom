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
            if CaptionText.endsClause(prev.text), prev.text.count > 6, row.text.count > 5 {
                let boundary = CaptionLanguage.Joint([.init(start:left.start,end:left.end,text:prev.text),
                                                      .init(start:right.start,end:right.end,text:row.text)],1)
                if !boundary.depends && !boundary.unfinished { output.append(row); continue }
            }
            let capacity = min(limit,point*(CaptionLanguage.chinese(text) ? 16 : 22))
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
