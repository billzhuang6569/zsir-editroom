import Foundation

extension SelfTest {
    @MainActor static func checkRecognitionScopes() throws {
        func cue(_ from:Double,_ text:String,_ length:Double = 0.75) -> SpeechCue {
            SpeechCue(words:[.init(start:from,end:from+length,text:text)])
        }
        func asset() -> MediaAsset {
            MediaAsset(path:"/offline/\(UUID()).mov",name:"test",kind:.video,duration:120,width:1920,height:1080,fps:30,hasAudio:true)
        }
        var p = Project()
        let a = asset(),b = asset(),link = UUID()
        p.assets = [a,b];p.captions = CaptionTrack()
        var old = [SpeechCue](), fresh = [SpeechCue]()
        for i in 0..<23 {
            old.append(cue(Double(i)*2,"旧\(i)"))
            fresh.append(cue(Double(i)*2,"新\(i)"))
        }
        old[0].edited = true
        old += [cue(46,"断句",1.5),cue(48,"合"),cue(48.75,"并"),cue(50,"删除")]
        fresh += [cue(46,"断"),cue(46.75,"句"),cue(48,"合并",1.5),cue(52,"新增")]
        let source = SourceCaptions(cues:old,partial:false,original:old.flatMap(\.words))
        p.sourceCaptions = [a.id:source]
        var clip = Clip(trackID:p.audioTracks[0].id,kind:.audio,assetID:a.id,start:0,duration:54,linkID:link)
        _ = source.bind(to:&clip,fps:p.fps)
        let video = Clip(trackID:p.videoTracks[0].id,kind:.video,assetID:a.id,start:0,duration:54,linkID:link)
        let voice = Clip(trackID:p.audioTracks[1].id,kind:.audio,assetID:b.id,start:0,duration:54)
        let later = Clip(trackID:p.audioTracks[0].id,kind:.audio,assetID:a.id,start:90,duration:10,sourceStart:60)
        p.clips = [clip,video,voice,later]
        let plan = try RecognitionPlan.make(.clips([video.id]),in:p)
        let islands = try RecognitionPlan.make(.clips([clip.id,later.id]),in:p)
        let rows = CaptionLayout.blocks(p){ _ in nil }
        let choice = try RecognitionPlan.make(.cues([rows[0].id,rows[2].id]),in:p,rows:rows)
        try verifyStudio(plan.targets == [clip.id] && plan.input.clip(voice.id) == nil &&
            choice.input.clip(voice.id) != nil && choice.targets == [clip.id] && choice.ranges.count == 2 &&
            islands.ranges == [0..<54,90..<100],"T05 / T12 video resolves to linked sound, selected cues retain mix, disjoint ranges exclude gap")
        let placed = RecognitionPlan.placed([.init(start:-0.2,end:1.5,text:"one"),.init(start:1,end:3,text:"padding")],in:90..<91)
        try verifyStudio(placed.count == 1 && placed[0].start == 90 && placed[0].end == 91,"T12 independent ranges rebase and clip to the selection")
        var draft = plan.input
        draft.clips[0].captionSheet = fresh
        let (staged,report) = try plan.stage(draft,in:p)
        let saved = try JSONDecoder().decode(Project.self,from:JSONEncoder().encode(staged))
        let changes = saved.pendingRecognition(source:nil)
        try verifyStudio(report.filled == 0 && report.pending == 27 && changes.count == 27 && saved.clips == p.clips &&
            changes.contains(where:{ $0.before == "断句" && $0.after == "断\n句" }) &&
            changes.contains(where:{ $0.before == "合\n并" && $0.after == "合并" }) &&
            changes.contains(where:{ $0.after.isEmpty }) && changes.contains(where:{ $0.before.isEmpty }),
            "T09 27 pending changes: split, join, deletion, insertion and text; save/reopen preserves old render")
        var locked = saved
        locked.audioTracks[0].locked = true
        try verifyStudio(locked.decideRecognition(changes[1],accept:true,all:true) == 0,"T09 locked clips reject changes")
        var changed = saved
        changed.clips[0].captionSheet?[2].revise("更新后的字")
        try verifyStudio(changed.decideRecognition(changes[2],accept:true,all:false) == 0,"T12 stale suggestion cannot overwrite a later edit")
        var cut = saved
        try verifyStudio(cut.decideRecognition(changes[1],accept:false,all:false) == 1 &&
            cut.decideRecognition(changes[2],accept:true,all:true) == 25 &&
            cut.pendingRecognition(source:nil).count == 1 &&
            cut.decideRecognition(changes[0],accept:true,all:false) == 1 &&
            cut.clips[0].captionSheet?[1] == old[1] && cut.sourceCaptions == p.sourceCaptions &&
            cut.clips[0].captionSheet?.first?.mixOnly == true &&
            cut.clips[0].captionTake?.words.first?.uncertainSource == true && cut.clip(voice.id) == voice,
            "T09 single ignore, batch skips conflict, single acceptance stays on this occurrence")
        let sourcePlan = try RecognitionPlan.make(.source(a.id),in:p)
        var sourceDraft = sourcePlan.input
        sourceDraft.clips[0].captionSheet = fresh
        var mixed = try sourcePlan.stage(sourceDraft,in:saved,baseline:source).0
        let sourceChanges = mixed.pendingRecognition(source:a.id)
        try verifyStudio(sourceChanges.count == 27 && mixed.decideRecognition(sourceChanges[1],accept:true,all:true) == 26 &&
            mixed.pendingRecognition(source:nil).count == 27 && mixed.clips == p.clips &&
            mixed.sourceCaptions?[a.id]?.original == source.original,"T10 accepting a source batch preserves its raw take and independent timeline reviews")
        let timeline = try RecognitionPlan.make(.timeline,in:p)
        let direct = try timeline.draft([.init(start:91,end:92,text:"新增")],reference:CaptionReference())
        let filled = try timeline.stage(direct,in:p)
        try verifyStudio(filled.1.filled == 1 && filled.0.clip(later.id)?.captionSheet?.first?.mixOnly == true &&
            filled.0.clip(clip.id) == clip && filled.0.sourceCaptions == p.sourceCaptions,
            "T12 first recognition fills a blank only; no speech elsewhere retains old captions")
        var refused = false
        do { _ = try timeline.draft([],reference:CaptionReference()) } catch { refused = true }
        try verifyStudio(refused,"T12 empty results reject before installation")
    }

    /// Read the actual PCM that would go to the recognizer. The second track is a
    /// second copy of the fixture at a different gain. Never play or upload audio.
    @MainActor static func checkRecognitionAudio(_ movie:URL) async throws {
        let media = MediaStore()
        guard let asset = await media.importFile(movie),asset.hasAudio,asset.duration >= 2 else {
            throw MCPToolError("T05 needs a non-silent movie fixture at least two seconds long")
        }
        var p = Project()
        p.assets = [asset];p.captions = CaptionTrack()
        let link = UUID()
        let cue = SpeechCue(words:[.init(start:0.5,end:1.5,text:"音轨")])
        let a = Clip(trackID:p.audioTracks[0].id,kind:.audio,assetID:asset.id,start:0.5,duration:1,sourceStart:0.5,
                     gainDB:-12,linkID:link,captioned:true,captionSheet:[cue])
        let b = Clip(trackID:p.audioTracks[1].id,kind:.audio,assetID:asset.id,start:0.5,duration:1,sourceStart:0.5,gainDB:-12)
        let v = Clip(trackID:p.videoTracks[0].id,kind:.video,assetID:asset.id,start:0.5,duration:1,sourceStart:0.5,linkID:link)
        p.clips = [a,b,v]
        let rows = CaptionLayout.blocks(p){ _ in nil }
        guard let row = rows.first else { throw MCPToolError("T05 missing cue") }
        let video = try RecognitionPlan.make(.clips([v.id]),in:p)
        let mix = try RecognitionPlan.make(.cues([row.id]),in:p,rows:rows)
        try await DoubaoLocalAudioPreparer.withWorkspace { folder in
            @MainActor func energy(_ plan:RecognitionPlan) async throws -> Double {
                let audio = try await DoubaoLocalAudioPreparer.prepare(project:plan.input,media:media,in:folder,range:plan.ranges[0])
                let payload = try Data(contentsOf:audio).dropFirst(44)
                try verifyStudio(abs(payload.count-32000) < 100,"T05 render exactly one second with no leading gap (\(payload.count) bytes)")
                return payload.withUnsafeBytes { buffer in
                    buffer.bindMemory(to:Int16.self).reduce(0.0) { $0 + abs(Double($1)) }
                }
            }
            let one = try await energy(video), both = try await energy(mix)
            try verifyStudio(one > 0 && both > one*1.8 && both < one*2.2,"T05 isolated linked audio vs actual two-track cue mix")
        }
    }
}
