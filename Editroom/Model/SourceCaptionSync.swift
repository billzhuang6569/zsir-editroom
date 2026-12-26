import Foundation

/// Source-clock spans, never playhead positions. A cue ID is only unique inside
/// its own sheet. The same words may be used many times, in different orders.
struct CaptionSpan:Codable,Equatable {
    var start:Double
    var end:Double
    func touches(_ other:Self) -> Bool { min(end,other.end)-max(start,other.start) > 0.000001 }
    func covers(_ w:Transcript.Word) -> Bool {
        let middle = w.start+(w.end-w.start)/2
        return middle >= start-0.000001 && middle < end-0.000001
    }
}

extension SourceCaptions {
    mutating func recordChanges(since previous:SourceCaptions) {
        let old = Dictionary(previous.cues.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
        let current = Dictionary(cues.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
        // Include both sides of a split or merge. Restoration is also a real
        // change even though the restored words have no "edited" flag.
        let changed = previous.cues.filter { current[$0.id] != $0 } + cues.filter { old[$0.id] != $0 }
        let ranges = (previous.changes ?? []) + changed.map { CaptionSpan(start:$0.from,end:$0.until) }
        var merged:[CaptionSpan] = []
        for span in ranges.sorted(by:{ $0.start < $1.start }) {
            if let last = merged.indices.last, merged[last].end >= span.start {
                merged[last].end = max(merged[last].end,span.end)
            } else { merged.append(span) }
        }
        changes = merged.isEmpty ? nil : merged
    }

    /// Three versions of one ASR word, which can itself be a whole sentence.
    /// Preserve newer changes to untouched characters. Diverging edits to
    /// the same span stay local until the editor explicitly resolves them.
    static func mergedText(base:String,source:String,edit:String) -> String? {
        guard base != edit else { return source }
        guard source != base, source != edit else { return edit }
        let original = Array(base)
        guard original.count + edit.count + source.count <= 2400 else { return nil }
        struct Hunk {
            let range:Range<Int>
            let text:[Character]
        }
        func changes(_ text:String) -> [Hunk] {
            let current = Array(text), delta = current.difference(from:original)
            let removed = Set(delta.removals.compactMap { if case .remove(let i,_,_) = $0 { return i }; return nil })
            let added = Set(delta.insertions.compactMap { if case .insert(let i,_,_) = $0 { return i }; return nil })
            var a = 0,b = 0,result:[Hunk] = []
            while a < original.count || b < current.count {
                let lo = a,first = b
                while removed.contains(a) { a += 1 }
                while added.contains(b) { b += 1 }
                if lo != a || first != b { result.append(Hunk(range:lo..<a,text:Array(current[first..<b]))) }
                if a < original.count && b < current.count { a += 1; b += 1 }
            }
            return result
        }
        var combined = changes(source)
        for item in changes(edit) {
            if let same = combined.first(where:{ $0.range == item.range }) {
                guard same.text == item.text else { return nil }
                continue
            }
            let bounds = item.range
            for other in combined {
                let r = other.range
                if r.overlaps(bounds) ||
                    (bounds.isEmpty && r.lowerBound < bounds.lowerBound && bounds.lowerBound < r.upperBound) ||
                    (r.isEmpty && bounds.lowerBound < r.lowerBound && r.lowerBound < bounds.upperBound) { return nil }
            }
            combined.append(item)
        }
        var output = original
        for hunk in combined.sorted(by:{ ($0.range.lowerBound,$0.range.upperBound) > ($1.range.lowerBound,$1.range.upperBound) }) {
            output.replaceSubrange(hunk.range,with:hunk.text)
        }
        return String(output)
    }

    /// Replace only words belonging to the edited occurrence. In particular,
    /// correcting the middle of a trimmed sentence cannot eat its hidden head
    /// and tail. Never match by substrings or by the current playback clock.
    mutating func applyOccurrence(_ edits:[SpeechCue],previous:[Transcript.Word],within span:CaptionSpan) -> Bool {
        guard let head = edits.first,let tail = edits.last,tail.until > head.from else { return false }
        let inside = cues.indices.filter { i in
            let cue = cues[i]
            return cue.from < span.end && cue.until > span.start && cue.words.contains(where:span.covers)
        }
        guard let a = inside.first,let b = inside.last,b-a+1 == inside.count else { return false }
        let left = cues[a], right = cues[b]
        guard let first = left.words.firstIndex(where:span.covers),let last = right.words.lastIndex(where:span.covers) else { return false }
        let matchedStart = left.words[first].start, matchedEnd = right.words[last].end
        // Do not turn a different ASR segmentation into a guess about ownership.
        guard abs(matchedStart-span.start) <= 0.12, abs(matchedEnd-span.end) <= 0.12 else { return false }
        let old = self
        let existing = cues[a...b].flatMap(\.words).filter(span.covers)
        let updated = edits.flatMap(\.words)
        var replacement = edits
        let anchors = existing.map(\.start)
        if previous.map(\.start) == anchors, updated.map(\.start) == anchors {
            var merged = existing
            for k in merged.indices {
                guard let text = Self.mergedText(base:previous[k].text,source:existing[k].text,edit:updated[k].text)
                else { return false }
                merged[k].text = text
            }
            var n = 0
            if edits.count == 1 {
                // A spelling edit keeps the source's own boundaries, hidden
                // state, speaker, original word timings and punctuation.
                for k in a...b {
                    for j in cues[k].words.indices where span.covers(cues[k].words[j]) {
                        if merged[n].text != cues[k].words[j].text {
                            cues[k].words[j].text = merged[n].text
                            cues[k].edited = true
                            cues[k].proposal = nil
                        }
                        n += 1
                    }
                }
                if cues != old.cues { recordChanges(since:old) }
                return true
            }
            for k in replacement.indices {
                for j in replacement[k].words.indices {
                    replacement[k].words[j] = merged[n]
                    n += 1
                }
            }
        } else if changes?.contains(where:{ $0.touches(span) }) == true &&
                    CaptionText.join(existing.map(\.text),prose:true) != CaptionText.join(previous.map(\.text),prose:true) {
            // A re-transcription or estimated boundary can change word identity.
            // Never replace an unrelated newer correction in that case.
            return false
        }
        if replacement.count == 1 && a == b {
            var cue = left
            let incoming = replacement[0]
            cue.words = Array(left.words[..<first]) + incoming.words + Array(left.words[(last+1)...])
            cue.edited = true
            cue.proposal = nil
            cue.hidden = nil
            replacement = [cue]
        } else {
            if first > 0 {
                var prefix = left
                prefix.words = Array(left.words[..<first]);prefix.hold = matchedStart
                replacement.insert(prefix,at:0)
            }
            if last+1 < right.words.count {
                var suffix = right
                suffix.words = Array(right.words[(last+1)...])
                replacement.append(suffix)
            }
            for k in replacement.indices {
                replacement[k].id = k == 0 ? left.id : UUID().uuidString
                replacement[k].manualBreak = true
                replacement[k].proposal = nil
                replacement[k].splitFrom = k == 0 ? nil : left.id
            }
        }
        cues.replaceSubrange(a...b,with:replacement)
        recordChanges(since:old)
        return true
    }
}

struct SourceCaptionDifference:Identifiable {
    let clip:UUID
    let asset:UUID
    let rows:[CaptionBlock]
    let incoming:[SpeechCue]
    let before:String
    let after:String
    let locked:Bool
    var id:String { rows[0].id }
    let conflict:Bool
    var tip:String {
        let target = after.isEmpty ? ui("隐藏这条字幕","Hide caption") : after
        let lines = [ui("素材字幕已更新","Source caption changed"),
                     ui("时间线　","Timeline  ")+before,ui("素材　　","Source  ")+target]
        return (lines+[locked ? ui("已锁定，请先解锁","Unlock to update") : ui("点击更新此处","Click to update here")]).joined(separator:"\n")
    }
}

private extension CaptionBlock {
    func sourceSpan(in clip:Clip) -> CaptionSpan? {
        guard let a = words.first?.source,let w = words.last else { return nil }
        let end = clip.sourceTime(at:w.spokenEnd ?? w.end)
        guard end > a else { return nil }
        return CaptionSpan(start:a,end:end)
    }
}

@MainActor
extension EditorModel {
    /// Called only for explicit edits to original speech, in the same undo
    /// transaction as the change to the occurrence. ASR, styling, translations,
    /// removing a caption from the film and accepting an update are not corrections.
    func mirrorOriginalEdits(_ rows:[CaptionBlock],in p:inout Project) {
        guard let id = p.captions?.id,p.captions?.locked == false else { return }
        let originals = rows.flatMap(\.parts).filter { $0.trackID == id }
        guard !originals.isEmpty else { return }
        var sheets:[UUID:SourceCaptions] = [:]
        // One MCP batch can edit two uses of a word in opposite directions.
        // Check all proposed spellings before installing either correction.
        var disputed = Set<String>()
        if originals.count > 1 {
            var writes:[UUID:[Double:[(String,String)]]] = [:]
            for b in originals {
                guard let cue = p.clip(b.clipID)?.captionSheet?.first(where:{ $0.id == b.cueKey }),
                      cue.hidden != true, cue.mixOnly != true else { continue }
                let old = project.clip(b.clipID)?.captionSheet?.first { $0.id == b.cueKey }
                for word in cue.words where old?.words.first(where:{ $0.start == word.start })?.text != word.text {
                    writes[b.assetID,default:[:]][word.start,default:[]].append((word.text,b.id))
                }
            }
            for spans in writes.values {
                for group in spans.values where Set(group.map(\.0)).count > 1 { disputed.formUnion(group.map(\.1)) }
            }
        }
        for b in originals {
            guard let key = b.cueKey,let c = p.clip(b.clipID),let asset = p.asset(c.assetID), isActiveSourceAudio(c,asset:asset), !c.isReversed,
                  !p.isLocked(c.trackID),let cues = c.captionSheet,
                  let i = cues.firstIndex(where:{ $0.id == key }),cues[i].hidden != true,
                  let span = b.sourceSpan(in:c) else { continue }
            let prior = project.clip(c.id)
            let timelineWords = prior?.captionTake?.words ?? []
            let was = prior?.captionSheet?.first { $0.id == key }
            let right = i+1 < cues.count && cues[i+1].splitFrom == key &&
                !(prior?.captionSheet?.contains(where:{ $0.id == cues[i+1].id }) ?? false)
            guard was != cues[i] || right else { continue }
            guard !disputed.contains(b.id),cues[i].mixOnly != true,
                  !cues[i].words.contains(where:{ $0.uncertainSource == true && span.covers($0) }),
                  !timelineWords.contains(where:{ $0.uncertainSource == true && span.covers($0) }) else {
                captionRecognitionMessage = ui("仅改此处","Changed here only")
                continue
            }
            var edits = right ? [cues[i],cues[i+1]] : [cues[i]]
            for k in edits.indices { edits[k].words = edits[k].words.filter(span.covers) }
            guard edits.allSatisfy({ !$0.words.isEmpty }) else { continue }
            var source = sheets[asset.id] ?? sourceSheet(asset).0
            let previous = was?.words.filter(span.covers) ?? b.words.map { w in
                Transcript.Word(start:w.source,end:c.sourceTime(at:w.spokenEnd ?? w.end),text:w.text)
            }
            guard source.applyOccurrence(edits,previous:previous,within:span) else {
                captionRecognitionMessage = ui("仅改此处","Changed here only")
                continue
            }
            sheets[asset.id] = source
        }
        if !sheets.isEmpty {
            if p.sourceCaptions == nil { p.sourceCaptions = [:] }
            for (id,sheet) in sheets { p.sourceCaptions?[id] = sheet }
        }
    }

    /// Derive a review, never a write. Reproject the edited words through each
    /// clip's own retime. Unaffected clips, unedited source ranges and translations
    /// never enter the diff. Group a 1→2 split or 2→1 merge into one acceptance.
    private func makeSourceDifferences() -> [SourceCaptionDifference] {
        let p = project
        guard let drafts = p.sourceCaptions,let track = p.captions,track.retired != true else { return [] }
        let originals = blocks(on:track.id).flatMap(\.parts)
        var preview = p
        var targets = Set<UUID>()
        for i in p.clips.indices {
            let c = p.clips[i]
            guard c.captioned == true, let id = c.assetID, let asset = p.asset(id), isActiveSourceAudio(c,asset:asset), let sheet = drafts[id],
                  let regions = sheet.changes, !regions.isEmpty, !c.isReversed else { continue }
            let area = CaptionSpan(start:c.sourceStart,end:c.sourceStart+c.sourceLength)
            guard regions.contains(where:{ $0.touches(area) }) else { continue }
            preview.clips[i].captionSheet = sheet.cues.filter { $0.until > area.start && $0.from < area.end }
            targets.insert(c.id)
        }
        guard !targets.isEmpty else { return [] }
        let newer = CaptionLayout.blocks(preview,track:track.id,joined:false,transcript:contentTranscript)
        let currentGroups = Dictionary(grouping:originals.filter{targets.contains($0.clipID)},by:\.clipID)
        let proposedGroups = Dictionary(grouping:newer.filter{targets.contains($0.clipID)},by:\.clipID)
        var result:[SourceCaptionDifference] = []
        for c in p.clips where targets.contains(c.id) {
            guard let id = c.assetID,let sheet = drafts[id],let regions = sheet.changes,
                  let old = currentGroups[c.id],!old.isEmpty else { continue }
            let fresh = proposedGroups[c.id] ?? []
            let byKey = Dictionary(sheet.cues.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
            // An inherited spelling can already be marked edited on the source.
            // Protect only local departures from the copy placed on this clip.
            let baseline = Dictionary((c.captionTake?.words ?? []).map { ($0.start,$0.text) },uniquingKeysWith:{ a,_ in a })
            let placed = Dictionary((c.captionSheet ?? []).map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
            var i = 0,j = 0
            while i < old.count {
                let origin = i
                guard var area = old[i].sourceSpan(in:c) else { i += 1;continue }
                i += 1
                while j < fresh.count, let a = fresh[j].sourceSpan(in:c), a.end <= area.start+0.000001 { j += 1 }
                let from = j
                while true {
                    if j < fresh.count, let a = fresh[j].sourceSpan(in:c), area.touches(a) {
                        area.end = max(area.end,a.end);j += 1;continue
                    }
                    if i < old.count, let a = old[i].sourceSpan(in:c), area.touches(a) {
                        area.end = max(area.end,a.end);i += 1;continue
                    }
                    break
                }
                guard regions.contains(where:{ $0.touches(area) }),
                      !(c.captionTake?.words.contains(where:{ $0.uncertainSource == true && area.covers($0) }) ?? false)
                else { continue }
                let prior = Array(old[origin..<i]), future = Array(fresh[from..<j])
                let before = prior.map(\.text).joined(separator:"\n"),after = future.map(\.text).joined(separator:"\n")
                guard before != after else { continue }
                if prior.count > future.count && prior.contains(where:{ $0.stopBefore }) &&
                    prior.map(\.text).joined() == future.map(\.text).joined() { continue }
                var incoming = future.compactMap { $0.cueKey.flatMap { byKey[$0] } }
                if incoming.isEmpty {
                    incoming = sheet.cues.filter { $0.hidden == true && $0.from < area.end && $0.until > area.start }
                }
                guard !incoming.isEmpty else { continue }
                let locked = track.locked || p.isLocked(c.trackID) || edits.subtitleLocks.contains(book.current.slot)
                let conflict = before.filter { !$0.isWhitespace } != after.filter { !$0.isWhitespace } &&
                    prior.contains { row in
                        guard row.handEdited else { return false }
                        guard let key = row.cueKey, let cue = placed[key] else { return true }
                        return cue.words.contains { word in
                            area.covers(word) && baseline[word.start] != word.text &&
                                !incoming.contains { $0.words.contains { $0.start == word.start && $0.text == word.text } }
                        }
                    }
                result.append(.init(clip:c.id,asset:id,rows:prior,incoming:incoming,before:before,after:after,locked:locked,conflict:conflict))
            }
        }
        return result.sorted { $0.rows[0].start < $1.rows[0].start }
    }

    var sourceDifferences:[SourceCaptionDifference] {
        if let cache = sourceDifferenceCache,cache.stamp == cutStamp { return cache.list }
        let list = makeSourceDifferences()
        var lookup:[String:Int] = [:]
        for (i,item) in list.enumerated() { for b in item.rows { lookup[b.id] = i } }
        sourceDifferenceCache = (cutStamp,list,lookup)
        return list
    }
    func sourceDifference(_ key:String) -> SourceCaptionDifference? {
        guard project.sourceCaptions != nil else { return nil }
        let list = sourceDifferences
        guard let i = sourceDifferenceCache?.lookup[key] else { return nil }
        return list[i]
    }

    @discardableResult func applySourceUpdates(_ only:SourceCaptionDifference? = nil,
                                               asset:UUID? = nil,ignored:Set<String> = []) -> Int {
        var p = project
        let count = prepareSourceUpdates(only,in:&p,asset:asset,ignored:ignored)
        guard count > 0 else { return 0 }
        mutate { $0 = p }
        return project == p ? count : 0
    }

    func prepareSourceUpdates(_ only:SourceCaptionDifference? = nil,in p:inout Project,
                              asset:UUID? = nil,ignored:Set<String> = []) -> Int {
        guard p == project,let track = p.captions,!track.locked,!cutRecoveryPending,!cutInFlight,
              !captionRecognitionActive,!edits.subtitleLocks.contains(book.current.slot) else { return 0 }
        let changes = sourceDifferences.filter { change in
            guard !change.locked, asset == nil || change.asset == asset, !ignored.contains(change.id) else { return false }
            guard let only else { return !change.conflict }
            return change.id == only.id && change.rows == only.rows && change.incoming == only.incoming
        }
        guard !changes.isEmpty else { return 0 }
        let rows = blocks(on:track.id)
        var count = 0
        for (id,items) in Dictionary(grouping:changes,by:\.clip) {
            guard let i = p.index(of:id), !p.isLocked(p.clips[i].trackID) else { continue }
            p.materialize(rows,limit:id)
            guard var cues = p.clips[i].captionSheet else { continue }
            for item in items {
                let keys = Set(item.rows.compactMap(\.cueKey))
                guard let first = item.rows.first?.cueKey,
                      keys.isSubset(of:Set(cues.map(\.id))) else { continue }
                cues.removeAll { keys.contains($0.id) }
                var incoming = item.incoming
                for j in incoming.indices {
                    if j == 0 { incoming[j].id = first;incoming[j].splitFrom = nil }
                    else {
                        incoming[j].splitFrom = first
                        if cues.contains(where:{ $0.id == incoming[j].id }) || incoming[j].id == first { incoming[j].id = UUID().uuidString }
                    }
                }
                cues.append(contentsOf:incoming)
                count += 1
            }
            p.clips[i].captionSheet = cues.sorted { $0.from < $1.from }
        }
        return count
    }
}
