import Foundation

/// Both sides are kept on the source clock. A regenerated take does not alter
/// playback, content, translations or export while the decision is pending.
struct RecognitionChange:Codable,Identifiable,Equatable {
    var id = UUID().uuidString
    let batch:UUID
    let source:UUID?
    let clipID:UUID
    let time:Double
    let track:UUID
    let path:String
    let assetID:UUID
    let start:Double
    let duration:Double
    let sourceStart:Double
    let speed:Double
    let ramp:SpeedRamp?
    let prior:[SpeechCue]
    let replacement:[SpeechCue]
    let anchor:String?
    let before:String
    let after:String
    var gapRepair: Bool?
    var repairCreatesTrack: Bool?
    var audioStreamID: Int32?
    var locked = false
    var conflict:Bool { prior.contains { $0.protectedChange || $0.breakBefore == true || $0.breakAfter == true } }
    var keys:[String] { prior.isEmpty ? [anchor].compactMap { $0 } : prior.map(\.id) }
}

extension RecognitionPlan {
    /// Compare only what is actually heard in this occurrence. Do not discard
    /// trimmed-off words when a user accepts a correction at a blade edge.
    private func groups(_ old:[SpeechCue], _ proposed:[SpeechCue], clip:Clip, track:UUID,
                        asset:MediaAsset, batch:UUID) -> [RecognitionChange] {
        let choices = selected[clip.id]
        let end = clip.sourceStart+clip.sourceLength
        func audible(_ word:Transcript.Word) -> Bool {
            clip.includesCaptionWord(word,sourceEnd:end,fps:input.fps)
        }
        var originals:[SpeechCue] = [], visible:[SpeechCue] = []
        for cue in old where choices?.contains(cue.id) != false {
            var cut = cue
            cut.words = cue.words.filter(audible)
            if !cut.words.isEmpty { originals.append(cue); visible.append(cut) }
        }
        var output:[RecognitionChange] = []
        SpeechCue.alignRuns(visible,proposed) { left,right in
            let prior = Array(originals[left])
            var fresh = Array(proposed[right])
            let before = visible[left].map(\.canonical).joined(separator:"\n")
            let after = fresh.map(\.canonical).joined(separator:"\n")
            guard before != after,let at = visible[left].first?.from ?? fresh.first?.from else { return }
            let anchor = left.lowerBound < originals.count ? originals[left.lowerBound].id : originals.last?.id
            if fresh.isEmpty {
                // Explicit removal is a local suppression, not a new blank for auto-fill.
                fresh = prior.map { cue in
                    var row = cue; row.hidden = true; row.proposal = nil
                    if source == nil { row.mixOnly = true }
                    return row
                }
            } else {
                for i in fresh.indices {
                    if prior.indices.contains(i) { fresh[i].id = prior[i].id }
                    if source == nil {
                        fresh[i].mixOnly = true
                        for k in fresh[i].words.indices { fresh[i].words[k].uncertainSource = true }
                    }
                }
                if let first = prior.first,let last = prior.last {
                    let leading = first.words.prefix { !audible($0) }
                    let trailing = last.words.reversed().prefix { !audible($0) }.reversed()
                    fresh[0].words.insert(contentsOf:leading,at:0)
                    fresh[fresh.count-1].words.append(contentsOf:trailing)
                }
            }
            let time = clip.start+clip.timelineSpan(from:clip.sourceStart,to:max(clip.sourceStart,at))
            output.append(RecognitionChange(batch:batch,source:source,clipID:clip.id,time:time,
                track:track,path:asset.path,assetID:asset.id,start:clip.start,duration:clip.duration,
                sourceStart:clip.sourceStart,speed:clip.speed,ramp:clip.ramp,prior:prior,replacement:fresh,
                anchor:anchor,before:before,after:after))
        }
        return output
    }

    func stage(_ draft:Project, in original:Project, baseline:SourceCaptions? = nil,
               batch:UUID = UUID()) throws -> (Project,RecognitionResult) {
        var next = original
        var report = RecognitionResult(batch:batch,skipped:skipped,ranges:ranges)
        var pending:[RecognitionChange] = []
        var found = false
        for clip in draft.clips where targets.contains(clip.id) {
            guard let asset = draft.asset(clip.assetID), let rows = clip.captionSheet, !rows.isEmpty,
                  let track = draft.captions?.id else { report.skipped += 1;continue }
            found = true
            let old = source == nil ? (original.clip(clip.id)?.captionSheet ?? []) : (baseline?.cues ?? [])
            if gapOnly {
                let prior = source == nil ? old : (baseline?.cues ?? [])
                let additions = rows.filter { cue in
                    !prior.contains { min($0.until,cue.until)-max($0.from,cue.from) > 0.000001 }
                }
                let changes = groups([],additions,clip:clip,track:track,asset:asset,batch:batch)
                pending += changes.map { change in
                    var repair = change
                    repair.gapRepair = true
                    repair.repairCreatesTrack = source == nil && original.captions == nil
                    repair.audioStreamID = clip.audioStreamID
                    return repair
                }
            } else if old.isEmpty {
                guard selected.isEmpty else { throw MCPToolError("stale_recognition") }
                if let source {
                    if next.sourceCaptions == nil { next.sourceCaptions = [:] }
                    next.sourceCaptions?[source] = SourceCaptions(cues:rows,partial:false,original:clip.captionTake?.words)
                } else if let i = next.index(of:clip.id) {
                    if next.captions == nil { next.captions = draft.captions }
                    next.captions?.retired = nil
                    var cues = rows
                    for j in cues.indices {
                        cues[j].mixOnly = true
                        for k in cues[j].words.indices { cues[j].words[k].uncertainSource = true }
                    }
                    next.clips[i].captionSheet = cues
                    next.clips[i].captionTake = CaptionTake(id:UUID(),words:cues.flatMap(\.words))
                    next.clips[i].usesSourceCaptions = nil
                    next.clips[i].waitingForCaptions = nil
                    next.clips[i].captioned = true
                    next.clips[i].continuousCaptions = true
                }
                report.filled += rows.count
            } else {
                pending += groups(old,rows,clip:clip,track:track,asset:asset,batch:batch)
            }
        }
        guard found else { throw MCPToolError(ui("未识别到可用语音，保留原稿。","No speech found. Original retained.")) }
        if !pending.isEmpty {
            if !gapOnly,let source,let baseline {
                if next.sourceCaptions == nil { next.sourceCaptions = [:] }
                next.sourceCaptions?[source] = baseline
            }
            report.pending = pending.count
            next.recognitionReviews = (next.recognitionReviews ?? []) + pending
        }
        return (next,report)
    }
}

extension Project {
    /// Validate the captured occurrence and old text at decision time, including
    /// after reopening a document. Unrelated changes to neighbouring words are OK.
    func pendingRecognition(source:UUID?, locked:Bool = false, baseline:SourceCaptions? = nil) -> [RecognitionChange] {
        let items = (recognitionReviews ?? []).filter { $0.source == source }
        guard !items.isEmpty else { return [] }
        var output:[RecognitionChange] = []
        let heard = items.contains { $0.gapRepair == true } && source == nil ? Set(CaptionCoverage.audibleClips(in:self).map(\.id)) : []
        for (id,group) in Dictionary(grouping:items,by:\.clipID) {
            let c = clip(id)
            let rows = source == nil ? (c?.captionSheet ?? []) :
                (source.flatMap { sourceCaptions?[$0]?.cues } ?? baseline?.cues ?? [])
            let index = Dictionary(rows.enumerated().map { ($1.id,$0) },uniquingKeysWith:{ a,_ in a })
            guard let asset = asset(source ?? c?.assetID) else { continue }
            for var item in group {
                guard asset.id == item.assetID,asset.path == item.path else { continue }
                if source == nil {
                    guard let c,!c.playsBackwards,c.start == item.start,c.duration == item.duration,
                          c.sourceStart == item.sourceStart,c.speed == item.speed,c.ramp == item.ramp else { continue }
                    if item.gapRepair == true {
                        guard heard.contains(id),c.audioStreamID == item.audioStreamID,captions?.retired != true,
                              captions?.id == item.track || (captions == nil && item.repairCreatesTrack == true) else { continue }
                    } else {
                        guard c.captioned == true,captions?.id == item.track else { continue }
                    }
                    item.locked = locked || captions?.locked == true || isLocked(c.trackID)
                } else {
                    guard asset.duration == item.duration,
                          item.gapRepair != true || asset.audioStreamID == item.audioStreamID else { continue }
                }
                if let first = item.prior.first {
                    guard let i = index[first.id],rows[i...].starts(with:item.prior) else { continue }
                } else {
                    guard let start = item.replacement.first?.from,let end = item.replacement.last?.until,
                          !rows.contains(where:{ min($0.until,end)-max($0.from,start) > 0.000001 }) else { continue }
                }
                output.append(item)
            }
        }
        return output.sorted { $0.time < $1.time }
    }

    /// Validate the batch once, splice by stable cue keys and retain the untouched
    /// portions of each sheet. A batch commit is one undoable project mutation.
    mutating func decideRecognition(_ item:RecognitionChange,accept:Bool,all:Bool,locked:Bool = false,
                                     baseline:SourceCaptions? = nil) -> Int {
        let live = pendingRecognition(source:item.source,locked:locked,baseline:baseline)
        guard live.contains(where: { $0.id == item.id && $0.batch == item.batch }) else { return 0 }
        let group = live.filter {
            $0.batch == item.batch && $0.track == item.track && !$0.locked &&
                (all ? !$0.conflict : $0.id == item.id)
        }
        guard !group.isEmpty else { return 0 }
        let done = Set(group.map(\.id))
        recognitionReviews?.removeAll { done.contains($0.id) }
        if recognitionReviews?.isEmpty == true { recognitionReviews = nil }
        guard accept else { return done.count }
        for (id,changes) in Dictionary(grouping:group,by:\.clipID) {
            let removed = Set(changes.flatMap(\.prior).map(\.id))
            let inserted = changes.flatMap(\.replacement)
            func revised(_ old:[SpeechCue]) -> [SpeechCue] {
                (old.filter { !removed.contains($0.id) } + inserted).sorted { $0.from < $1.from }
            }
            if let source = item.source {
                let old = sourceCaptions?[source] ?? baseline ?? SourceCaptions(cues:[],partial:true)
                var updated = old
                updated.cues = revised(old.cues)
                if updated.original == nil { updated.original = old.cues.flatMap(\.words) }
                updated.recordChanges(since:old)
                if sourceCaptions == nil { sourceCaptions = [:] }
                sourceCaptions?[source] = updated
            } else if let i = index(of:id) {
                if item.gapRepair == true {
                    if captions == nil { captions = CaptionTrack(uid:item.track) }
                    clips[i].captioned = true
                    clips[i].waitingForCaptions = nil
                }
                let updated = revised(clips[i].captionSheet ?? [])
                clips[i].captionSheet = updated
                clips[i].captionTake = CaptionTake(id:UUID(),words:updated.flatMap(\.words))
            }
        }
        return done.count
    }
}

struct RecognitionLookup {
    let stamp:CutStamp
    let source:UUID?
    let locked:Bool
    let list:[RecognitionChange]
    let lookup:[String:Int]
}

@MainActor
extension EditorModel {
    private func reviewIndex(source:UUID?) -> RecognitionLookup {
        let locked = edits.subtitleLocks.contains(book.current.slot)
        if let cache = recognitionLookup,cache.stamp == cutStamp,cache.source == source,cache.locked == locked {
            return cache
        }
        let fallback = source.flatMap { project.asset($0) }.map { sourceSheet($0).0 }
        let list = project.pendingRecognition(source:source,locked:locked,baseline:fallback)
        var lookup:[String:Int] = [:]
        for (i,item) in list.enumerated() {
            for key in item.keys {
                let row = "\(item.track.uuidString)/\(item.clipID.uuidString)/\(key)"
                if lookup[row] == nil || item.prior.isEmpty == false { lookup[row] = i }
            }
        }
        let cache = RecognitionLookup(stamp:cutStamp,source:source,locked:locked,list:list,lookup:lookup)
        recognitionLookup = cache
        return cache
    }

    func recognitionChanges(source:UUID? = nil) -> [RecognitionChange] { reviewIndex(source:source).list }

    func recognitionChange(for row:CaptionBlock,source:UUID? = nil) -> RecognitionChange? {
        let cache = reviewIndex(source:source)
        for part in row.parts {
            if let index = cache.lookup[part.id] { return cache.list[index] }
        }
        return nil
    }

    func resolvingRecognition(_ item:RecognitionChange,accept:Bool,all:Bool = false) throws -> (Project,Int) {
        guard !captionRecognitionActive,!translation.active else { throw MCPToolError("job_in_progress") }
        var next = project
        var baseline: SourceCaptions?
        if item.gapRepair == true,accept {
            if let source = item.source,let asset = project.asset(source) {
                baseline = sourceSheet(asset).0
                if project.sourceCaptions?[source] == nil { baseline?.partial = true }
            } else if item.source == nil {
                let ids = Set(recognitionChanges().filter { $0.batch == item.batch && (all || $0.id == item.id) }.map(\.clipID))
                if project.captionedClips.contains(where: { ids.contains($0.id) && $0.captionSheet == nil }) {
                    let rows = CaptionLayout.blocks(project,joined:false,transcript:contentTranscript)
                    next.materialize(rows.filter { ids.contains($0.clipID) })
                }
            }
        }
        let count = next.decideRecognition(item,accept:accept,all:all,
                                           locked:edits.subtitleLocks.contains(book.current.slot),baseline:baseline)
        guard count > 0 else {
            throw MCPToolError(ui("字幕已变化或锁定，请逐条核对。","Captions changed or locked. Review individual changes."))
        }
        if accept && item.source == nil {
            next.previousCaptions = project.captionRevision(transcript: audioOccurrenceTranscript)
        }
        guard captionWriteAllowed(next) else { throw MCPToolError(captionRecognitionMessage) }
        return (next,count)
    }

    @discardableResult func resolveRecognition(_ item:RecognitionChange,accept:Bool,all:Bool = false) -> Int {
        do {
            let pending = recognitionChanges(source:item.source).filter { $0.batch == item.batch }.count
            let (next,count) = try resolvingRecognition(item,accept:accept,all:all)
            try edits.checkLocks(project,next,slot:book.current.slot)
            mutate { $0 = next }
            guard project.recognitionReviews == next.recognitionReviews else { return 0 }
            if accept,item.gapRepair == true,item.source == nil { selectedCaptionTrack = project.captions?.id }
            if contentSession.document.assetID == item.source { refreshContent() }
            let skipped = all ? pending-count : 0
            captionRecognitionMessage = skipped > 0
                ? ui("已处理 \(count) 处 · 跳过 \(skipped) 处，请逐条核对","\(count) resolved · Review \(skipped) skipped changes individually")
                : ""
            return count
        } catch {
            captionRecognitionMessage = InterviewSession.message(error)
            return 0
        }
    }
}
