import Foundation

/// One original-language sheet in the library, always on the file clock. A
/// timeline occurrence gets its own copy when placed. Editing either copy never
/// changes the on-device ASR cache, the original file, or a different cut.
struct SourceCaptions: Codable, Equatable {
    var cues: [SpeechCue]
    var partial: Bool
    /// Recognition is an immutable recovery point, not a second working manuscript.
    var original:[Transcript.Word]?
    var changes:[CaptionSpan]?
    /// Splitting one recognized token creates two display fragments sharing
    /// its identity. Text editing and formatting still address the original word.
    var words:[Transcript.Word] {
        var manuscript:[Transcript.Word] = []
        for cue in cues {
            for word in cue.words {
                if cue.estimated == true,let id = word.identityUs,let i = manuscript.indices.last,
                   manuscript[i].identityUs == id, abs(manuscript[i].end-word.start) < 0.000001 {
                    manuscript[i].text += word.text
                    manuscript[i].end = word.end
                } else { manuscript.append(word) }
            }
        }
        return manuscript
    }

    static func speech(in p:Project, asset:MediaAsset, transcript:Transcript?, firstStream:Int32? = nil) -> ([Transcript.Word], Bool) {
        if let raw = transcript, !raw.isEmpty { return (raw.words,false) }
        // Old projects may have only a mix take. Never assign another angle's
        // dialogue to this source, or count a repeated use twice.
        var seen = Set<Double>()
        let words = p.clips.filter { $0.assetID == asset.id && ($0.audioStreamID ?? firstStream) == (asset.audioStreamID ?? firstStream) && $0.kind == .audio && !$0.isReversed }
            .compactMap(\.captionTake).flatMap(\.words)
            .filter { $0.uncertainSource != true && seen.insert($0.start).inserted }
            .sorted { $0.start < $1.start }
        return (words,!words.isEmpty)
    }

    static func make(_ words:[Transcript.Word], partial:Bool, preserving prior:SourceCaptions?) -> SourceCaptions {
        if let prior, !prior.partial || words.isEmpty || partial { return prior }
        // A later full transcript fills holes in an older partial transcript.
        // Keep hand-timed and corrected spans intact, even if ASR tokenization changed.
        let keep = prior?.cues.filter { $0.edited == true || $0.manualBreak == true || $0.hidden == true } ?? []
        let fresh = words.filter { w in
            w.start.isFinite && w.end.isFinite && w.start >= 0 && w.end > w.start && w.end < 1e10 &&
            !keep.contains { $0.from < w.end && w.start < $0.until }
        }
        var cues = SpeechSegmentation.make(fresh,reference:CaptionReference(),style:CaptionStyle(),
                                           size:CGSize(width:1920,height:1080))
        // The line breaker can join terms, decimals and punctuation to measure
        // them. Never let that erase source anchors (old marks, selections and
        // Agent quotes refer to those exact positions). Project its boundaries
        // back onto the source clock, keeping unambiguous punctuation fixes.
        var cursor = 0
        for i in cues.indices {
            let next = i+1 < cues.count ? cues[i+1].from : Double.infinity
            let begin = cursor
            while cursor < fresh.count && fresh[cursor].start < next { cursor += 1 }
            let normalized = Dictionary(cues[i].words.map { ($0.start,$0) },uniquingKeysWith:{ a,_ in a })
            cues[i].words = fresh[begin..<cursor].map { word in
                var anchored = word
                if let match = normalized[word.start], match.end == word.end { anchored.text = match.text }
                return anchored
            }
            cues[i].id = "source-\(Int64((cues[i].from*1e6).rounded()))-\(i)"
        }
        cues.removeAll { $0.words.isEmpty }
        if !keep.isEmpty {
            // Do not extend the reading time of a new row across a kept passage.
            var separated:[SpeechCue] = []
            for cue in cues {
                var chunk = cue
                chunk.words = []
                for word in cue.words {
                    if let tail = chunk.words.last, keep.contains(where:{ $0.from >= tail.end && $0.until <= word.start }) {
                        separated.append(chunk)
                        chunk.id = "\(cue.id)-\(chunk.words.count)-\(word.sourceUs ?? 0)"
                        chunk.words = []
                    }
                    chunk.words.append(word)
                }
                if !chunk.words.isEmpty { separated.append(chunk) }
            }
            cues = (separated+keep).sorted { $0.from < $1.from }
        }
        return SourceCaptions(cues:cues,partial:partial,original:words,changes:prior?.changes)
    }

    /// Freeze just the intersecting source cues. Both manual placements and
    /// compiled Agent drafts call this same routine. Future edits never
    /// silently replace these snapshots.
    func bind(to clip:inout Clip, fps:Double) -> Bool {
        guard clip.kind == .audio, clip.playsSource, !clip.playsBackwards,
              clip.duration > 0, clip.sourceLength > 0, clip.captioned != true,
              clip.captionSheet == nil, clip.captionTake == nil else { return false }
        let finish = clip.sourceStart+clip.sourceLength
        let rows = cues.filter { $0.until > clip.sourceStart && $0.from < finish }
        guard rows.contains(where:{ cue in
            cue.hidden != true && cue.words.contains { clip.includesCaptionWord($0,sourceEnd:finish,fps:fps) }
        }) else { return false }
        clip.captionSheet = rows
        clip.captionTake = CaptionTake(id:UUID(),words:rows.flatMap(\.words))
        clip.captioned = true
        clip.usesSourceCaptions = true
        clip.continuousCaptions = true
        clip.waitingForCaptions = nil
        return true
    }

    /// The normal projection and split logic can be reused without ever creating
    /// a real timeline/track or inventing a second implementation of time mapping.
    func projection(_ asset:MediaAsset) -> Project {
        var p = Project()
        p.fps = asset.fps.isFinite && asset.fps > 1 ? asset.fps : 30
        p.assets = [asset]
        p.captions = CaptionTrack(uid:asset.id)
        p.clips = [Clip(id:asset.id,trackID:p.audioTracks[0].id,kind:.audio,assetID:asset.id,audioStreamID:asset.audioStreamID,
                        start:0,duration:asset.duration,captioned:true,captionSheet:cues)]
        return p
    }
}

/// Cache only the current source's segmentation. No mutable caption state lives
/// here. Changing the file, pending recognition or undoing a correction invalidates it.
final class SourceCaptionCache {
    private var asset:MediaAsset?
    private var input:[Transcript.Word] = []
    private var base:SourceCaptions?
    private var result = SourceCaptions(cues:[],partial:false)
    private var rows:[CaptionBlock] = []
    func resolve(_ a:MediaAsset, in p:Project, raw:Transcript?, firstStream:Int32?) -> (SourceCaptions,[CaptionBlock]) {
        let prior = p.sourceCaptions?[a.id]
        let (words,partial) = prior?.partial == false ? ([],false) : SourceCaptions.speech(in:p,asset:a,transcript:raw,firstStream:firstStream)
        if asset != a || base != prior || input != words || (prior == nil && partial != result.partial) {
            asset = a; base = prior; input = words
            result = SourceCaptions.make(words,partial:partial,preserving:prior)
            rows = CaptionLayout.blocks(result.projection(a)) { _ in nil }
        }
        return (result,rows)
    }
}

@MainActor
extension EditorModel {
    var captionInspectorSourceID:UUID? {
        if captionsFocused || !captionSelection.isEmpty { return nil }
        return documentSourceID
    }

    var documentSourceID:UUID? {
        if contentSession.pinned { return project.asset(contentSession.document.assetID)?.id }
        if let id = project.asset(sourceReviewID)?.id { return id }
        if mediaSelection.count == 1 { return project.asset(mediaSelection.first)?.id }
        return project.assets.first(where:{ mediaSelection.contains($0.id) })?.id
    }

    func sourceSheet(_ asset:MediaAsset) -> (SourceCaptions,[CaptionBlock]) {
        sourceCaptionCache.resolve(asset,in:project,raw:contentTranscript(asset),firstStream:media.runtimes[asset.id]?.audioStreams.first?.id)
    }
    func inspectorRows(_ source:UUID?) -> [CaptionBlock] {
        guard let source else { return captionBlocks }
        guard let asset = project.asset(source) else { return [] }
        return sourceSheet(asset).1
    }

    /// On blur (including a fast source switch) address the original asset by
    /// identity, not the current inspector. Reject a stale row rather than retargeting.
    @discardableResult
    func updateSourceCaptions(_ source:UUID, rows:[CaptionBlock],
                              _ update:(inout Project) throws -> Void) -> Bool {
        guard let asset = project.asset(source), !rows.isEmpty, !cutInFlight, !cutRecoveryPending else { return false }
        let (base,current) = sourceSheet(asset)
        let existing = Dictionary(current.map { ($0.id,$0.text) },uniquingKeysWith:{ a,_ in a })
        guard rows.allSatisfy({ $0.assetID == source && $0.trackID == source && existing[$0.id] == $0.text }) else { return false }
        var projection = base.projection(asset)
        do { try update(&projection) }
        catch { captionRecognitionMessage = InterviewSession.message(error); return false }
        guard let cues = projection.clips.first?.captionSheet, cues != base.cues else { return false }
        var sheet = SourceCaptions(cues:cues,partial:base.partial,original:base.original)
        sheet.recordChanges(since:base)
        mutate { p in
            if p.sourceCaptions == nil { p.sourceCaptions = [:] }
            p.sourceCaptions?[source] = sheet
        }
        guard project.sourceCaptions?[source] == sheet else { return false }
        if contentSession.document.assetID == source { refreshContent() }
        return true
    }

    func splitSourceCaption(_ source:UUID, block:CaptionBlock, value:String, caret:Int) -> String? {
        var target:String?
        let changed = updateSourceCaptions(source,rows:[block]) { p in
            target = try p.splitCue(block,value:value,caret:caret)
        }
        return changed ? target : nil
    }

    func seekSourceCaption(_ id:UUID, at time:Double, until end:Double) {
        guard let asset = project.asset(id) else { return }
        if isPlaying { pause() }
        contentSession.stop()
        stopInterviewPreview()
        if mediaSelection != [id] { clearMediaPicks(); mediaSelection = [id] }
        if !media.isOffline(asset) && media.runtimes[id] != nil {
            browser.stop()
            browser.open(asset,model:self)
            guard browser.target?.id == id else { return }
            if sourceReviewID != id { sourceReviewID = id }
            focusArea(.media)
            let grid = browser.range.grid
            let i = grid.index(time)
            let first = grid.time(i) + 1e-7 < time && grid.time(i+1) < end ? i+1 : i
            browser.seek(grid.time(first),reveal:true)
            browser.show(self)
        }
    }

    func showTimelineCaptions() {
        contentSession.pinned = false
        leaveSource()
        clearMediaPicks()
        sourceCaptionSelection = []
        captionEditRequest = nil
        focusCaptions()
    }
}

@MainActor
extension EditorModel {
    func revealSourceCaptions(_ id:UUID) {
        guard let asset = project.asset(id) else { return }
        let saved = sourceSheet(asset).0
        var sheet = saved
        for i in sheet.cues.indices { sheet.cues[i].hidden = nil }
        sheet.recordChanges(since:saved)
        mutate { $0.sourceCaptions?[id] = sheet }
    }

    func restoreSourceTranscript(_ id:UUID) {
        guard let saved = project.sourceCaptions?[id], let original = saved.original else { return }
        var reset = SourceCaptions.make(original,partial:saved.partial,preserving:nil)
        reset.recordChanges(since:saved)
        mutate { $0.sourceCaptions?[id] = reset }
        if contentSession.document.assetID == id { refreshContent() }
    }

    var canFillSourceCaptions:Bool {
        guard !captionRecognitionActive, project.captions?.retired != true,
              project.captions?.locked != true, !edits.subtitleLocks.contains(book.current.slot) else { return false }
        let candidates = project.mixTargets
        var checked = Set<UUID>()
        for c in project.clips where candidates.contains(c.id) && c.captioned != true && c.captionSheet == nil && c.captionTake == nil {
            guard let id = c.assetID, checked.insert(id).inserted, let a = project.asset(id) else { continue }
            if project.sourceCaptions?[id] != nil || contentTranscript(a)?.isEmpty == false ||
                project.clips.contains(where:{ $0.assetID == id && $0.captionTake?.words.contains(where:{ $0.uncertainSource != true }) == true }) { return true }
        }
        return false
    }

    func fillSourceCaptions() {
        let targets = project.mixTargets
        var n = 0
        mutate { p in n = composeSourceCaptions(in:&p,ids:targets) }
        if n > 0, let track = project.captions {
            selectCaptionTrack(track.id)
            showTimelineCaptions()
            captionRecognitionMessage = ui("已补齐 \(n) 个片段，原有校对已保留。","Filled \(n) clips. Existing edits kept.")
        } else {
            captionRecognitionMessage = ui("没有可补齐的原声。可按时间线声音重新识别。","No matching source speech. Transcribe the mix instead.")
        }
    }

    func applyContent(_ edit:ContentEdit,to p:inout Project) {
        edit.apply(to:&p)
        composeSourceCaptions(in:&p,ids:edit.sourceClipIDs,savedCues:edit.savedCues)
    }

    /// MCP placements go through MagicEdit. Use a scratch copy for the overlap
    /// and audible-track decision, then carry only the new clips into that edit.
    func withSourceCaptions(_ clips:[Clip],in project:Project) -> [Clip] {
        var proposed = project
        let ids = Set(clips.map(\.id))
        proposed.clips += clips
        proposed.materializeTokens()
        proposed.resolveOverlaps(keeping:ids)
        composeSourceCaptions(in:&proposed,ids:ids)
        return clips.map { clip in
            guard let placed = proposed.clip(clip.id) else { return clip }
            var next = clip
            next.waitingForCaptions = placed.waitingForCaptions
            guard placed.usesSourceCaptions == true else { return next }
            next.usesSourceCaptions = true;next.captioned = true
            next.continuousCaptions = placed.continuousCaptions
            next.captionSheet = placed.captionSheet;next.captionTake = placed.captionTake
            return next
        }
    }

    /// The input IDs are new *source* placements or an explicit backfill, never
    /// timeline copies. Silence and overlaps cannot manufacture transcript text.
    /// Freeze the source-clock cues, then let the normal projector handle edits,
    /// speed ramps and frame snapping each time the timeline changes.
    @discardableResult func composeSourceCaptions(in p:inout Project,ids:Set<UUID>,savedCues:[UUID:[SpeechCue]] = [:]) -> Int {
        guard !ids.isEmpty, p.captions?.retired != true, p.captions?.locked != true,
              !edits.subtitleLocks.contains(book.current.slot) else { return 0 }
        let requested = p.mixTargets.intersection(ids)
        guard !requested.isEmpty else { return 0 }
        var sources:[UUID:SourceCaptions] = [:]
        var pending:[(index:Int,clip:Clip)] = []
        let heard = Set(p.audioTracks.filter(p.isAudible).map(\.id))

        for i in p.clips.indices where requested.contains(p.clips[i].id) {
            let c = p.clips[i]
            guard !c.isReversed, c.captioned != true, c.captionSheet == nil, c.captionTake == nil,
                  let asset = p.asset(c.assetID), asset.kind == .audio || asset.hasAudio,
                  c.duration > 0, c.sourceLength > 0 else { continue }
            if !isActiveSourceAudio(c,asset:asset) {
                // Older occurrences retain their recorded stream even after a default switch.
                var input = asset
                input.audioStreamID = c.audioStreamID
                let saved = sourceAudioEdition(for:c,in:p)?.captions
                let fallback = savedCues[c.id].map { SourceCaptions(cues:$0,partial:true) }
                guard let sheet = saved ?? contentTranscript(input).map({ SourceCaptions.make($0.words,partial:false,preserving:nil) }) ?? fallback else {
                    p.clips[i].waitingForCaptions = true
                    continue
                }
                var placed = c
                if sheet.bind(to:&placed,fps:p.fps) { pending.append((i,placed)) }
                continue
            }
            if sources[asset.id] == nil {
                // Use exactly the evidence shown in the inspector, including
                // confirmed portions of older projects with no file ASR cache.
                if let draft = p.sourceCaptions?[asset.id], !draft.partial { sources[asset.id] = draft }
                else {
                    let transcript = contentTranscript(asset)
                    // A range dropped on top of its previous use may already
                    // have displaced that use in p. Read the original take first.
                    let base = transcript == nil && project.asset(asset.id) == asset && project.sourceCaptions?[asset.id] == p.sourceCaptions?[asset.id] ? project : p
                    sources[asset.id] = sourceCaptionCache.resolve(asset,in:base,raw:transcript,firstStream:media.runtimes[asset.id]?.audioStreams.first?.id).0
                }
            }
            guard var sheet = sources[asset.id] else { continue }
            // Current text and intentional hides take precedence. A historical
            // card can supply verified words when no source sheet survives.
            if sheet.cues.isEmpty, p.sourceCaptions?[asset.id] == nil, let cues = savedCues[c.id] {
                sheet = SourceCaptions(cues:cues,partial:true)
            }
            var placed = c
            if sheet.bind(to:&placed,fps:p.fps) {
                pending.append((i,placed))
            } else if sheet.cues.isEmpty && p.sourceCaptions?[asset.id] == nil && contentTranscript(asset) == nil {
                p.clips[i].waitingForCaptions = true
            } else {
                p.clips[i].waitingForCaptions = nil
            }
        }
        guard !pending.isEmpty else { return 0 }
        let active = p.captionedClips.filter { heard.contains($0.trackID) } + pending.map(\.clip)
        let excluded = CaptionLayout.overlappingSpeech(active,fps:p.fps)
        var count = 0
        for (i,clip) in pending {
            // If no audible word survives at all, don't create an empty track.
            // Keep partial overlaps in the snapshot so moving/muting restores them.
            if let conflicts = excluded[clip.id],
               !(clip.captionSheet ?? []).contains(where:{ cue in
                   cue.hidden != true && cue.words.contains { !conflicts.contains($0.start) &&
                       clip.includesCaptionWord($0,sourceEnd:clip.sourceStart+clip.sourceLength,fps:p.fps) }
               }) { continue }
            if p.captions == nil { p.captions = CaptionTrack() }
            p.clips[i] = clip
            count += 1
        }
        return count
    }

    /// Called on a transcript notification. Re-check identity, locks, audibility
    /// and waiting state now, not when the background recognition was launched.
    func resolveWaitingCaptions() {
        guard !cutInFlight,!cutRecoveryPending,!captionRecognitionActive,
              project.captions?.retired != true,project.captions?.locked != true else { return }
        let ids = Set(project.clips.compactMap { clip -> UUID? in
            guard clip.waitingForCaptions == true, clip.captioned != true,
                  let asset = project.asset(clip.assetID),
                  sourceAudioEdition(for:clip,in:project)?.captions != nil || audioOccurrenceTranscript(clip) != nil || (isActiveSourceAudio(clip,asset:asset) && contentTranscript(asset) != nil) else { return nil }
            return clip.id
        })
        guard !ids.isEmpty else { return }
        mutate { p in composeSourceCaptions(in:&p,ids:ids) }
    }

    /// Trimming never deletes a snapshot. Extend only the previously unrepresented
    /// source range; a corrected, hidden or accepted mixed cue owns its entire span.
    func refreshPlacedCaptions(in p:inout Project,prior:Project) {
        guard p.captions?.retired != true, p.captions?.locked != true,
              !edits.subtitleLocks.contains(book.current.slot) else { return }
        let old = Dictionary(prior.clips.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
        var unbound = Set<UUID>()
        for i in p.clips.indices {
            let c = p.clips[i]
            guard c.kind == .audio, c.playsSource, !c.isReversed, !p.isLocked(c.trackID),
                  let before = old[c.id],before.assetID == c.assetID,
                  c.sourceStart < before.sourceStart-0.000001 ||
                    c.sourceStart+c.sourceLength > before.sourceStart+before.sourceLength+0.000001,
                  let asset = p.asset(c.assetID) else { continue }
            guard var existing = c.captionSheet, c.captioned == true else {
                if c.captioned != true && c.waitingForCaptions != false { unbound.insert(c.id) }
                continue
            }
            guard isActiveSourceAudio(c,asset:asset), c.usesSourceCaptions == true || p.sourceCaptions?[asset.id] != nil else { continue }
            let sheet = p.sourceCaptions?[asset.id] ?? sourceCaptionCache.resolve(asset,in:p,raw:contentTranscript(asset),firstStream:media.runtimes[asset.id]?.audioStreams.first?.id).0
            let stop = c.sourceStart+c.sourceLength, previousStop = before.sourceStart+before.sourceLength
            let starts = Set(existing.flatMap(\.words).map(\.start))
            var keys = Set(existing.map(\.id))
            let spans = existing.map { $0.from..<$0.until }
            var extra:[SpeechCue] = []
            for var cue in sheet.cues where cue.until > c.sourceStart && cue.from < stop &&
                (cue.from < before.sourceStart || cue.until > previousStop) {
                cue.words = cue.words.filter { w in
                    (w.start < before.sourceStart || w.end > previousStop) &&
                    !starts.contains(w.start) && !spans.contains { $0.overlaps(w.start..<w.end) } &&
                    c.includesCaptionWord(w,sourceEnd:stop,fps:p.fps)
                }
                guard !cue.words.isEmpty else { continue }
                if !keys.insert(cue.id).inserted { cue.id = UUID().uuidString }
                extra.append(cue)
            }
            guard !extra.isEmpty else { continue }
            existing += extra
            p.clips[i].captionSheet = existing.sorted { $0.from < $1.from }
            if let take = c.captionTake {
                let words = take.words + extra.flatMap(\.words)
                p.clips[i].captionTake = CaptionTake(id:take.id,words:words.sorted { $0.start < $1.start })
            }
        }
        if !unbound.isEmpty { composeSourceCaptions(in:&p,ids:unbound) }
        let changed = p.clips.compactMap { c -> UUID? in
            guard c.continuousCaptions == true else { return nil }
            guard let before = old[c.id] else { return c.id }
            return before.start != c.start || before.duration != c.duration || before.sourceStart != c.sourceStart ||
                before.speed != c.speed || before.ramp != c.ramp || before.trackID != c.trackID ||
                before.continuousCaptions != c.continuousCaptions ? c.id : nil
        }
        p.reflowCaptionCuts(Set(changed))
    }
}

extension CaptionLayout {
    /// Sweep actual speech on overlapping audio lanes. A silent part of a
    /// recording cannot disqualify an entire second interview.
    static func overlappingSpeech(_ clips:[Clip],fps:Double) -> [UUID:Set<Double>] {
        guard Set(clips.map(\.trackID)).count > 1 else { return [:] }
        struct Token {
            let clip:UUID
            let track:UUID
            let source:Double
            let start:Double
            let end:Double
            let composite:Bool
        }
        var words:[Token] = []
        for c in clips {
            let stop = c.sourceStart+c.sourceLength
            for cue in c.captionSheet ?? [] where cue.hidden != true {
                for w in cue.words where c.includesCaptionWord(w,sourceEnd:stop,fps:fps) {
                    let lo = max(c.sourceStart,w.start), hi = min(stop,w.end)
                    let a = c.start+c.timelineSpan(from:c.sourceStart,to:lo)
                    let b = c.start+c.timelineSpan(from:c.sourceStart,to:hi)
                    words.append(Token(clip:c.id,track:c.trackID,source:w.start,start:a,end:b,composite:cue.mixOnly == true))
                }
            }
        }
        var active:[Token] = [], overlaps:[UUID:Set<Double>] = [:]
        let tolerance = 0.5/fps
        for w in words.sorted(by:{ $0.start < $1.start }) {
            active.removeAll { $0.end <= w.start+tolerance }
            for a in active where w.track != a.track && min(w.end,a.end)-w.start > tolerance {
                if !a.composite { overlaps[a.clip,default:[]].insert(a.source) }
                if !w.composite { overlaps[w.clip,default:[]].insert(w.source) }
            }
            active.append(w)
        }
        return overlaps
    }
}
