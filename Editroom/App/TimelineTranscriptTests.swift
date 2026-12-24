import Foundation

extension SelfTest {
    @MainActor static func checkTimelineTranscript() throws {
        func asset() -> MediaAsset {
            MediaAsset(path:"/nonexistent/\(UUID()).mov",name:"Test",kind:.video,duration:10,width:1920,height:1080,fps:30,hasAudio:true)
        }
        func cue(_ text:String,_ from:Double,_ end:Double) -> SpeechCue {
            SpeechCue(words:[.init(start:from,end:end,text:text)])
        }
        func rows(_ p:Project) -> [CaptionBlock] { CaptionLayout.blocks(p) { _ in nil } }
        let m = EditorModel(slot:UUID().uuidString,background:true)
        defer { m.forgetSlot() }
        let a = asset(), b = asset(), c = asset()
        var p = Project()
        let track = p.audioTracks[0].id
        p.assets = [a,b,c]
        let sheet = SourceCaptions(cues:[cue("第一句",0.5,1.5),cue("第二句",4.5,5.5)],partial:false)
        p.sourceCaptions = [a.id:sheet]
        var single = Clip(trackID:track,kind:.audio,assetID:a.id,start:0,duration:3)
        _ = sheet.bind(to:&single,fps:30)
        p.captions = CaptionTrack()
        p.clips = [single]
        let short = p
        p.clips[0].trimTail(to:7)
        m.refreshPlacedCaptions(in:&p,prior:short)
        try verifyStudio(rows(p).map(\.text) == ["第一句","第二句"],"T01 extending a source clip adds missing words")
        let long = p
        p.setCaptionText(rows(p)[1],to:"")
        p.clips[0].trimTail(to:3)
        let hidden = p
        p.clips[0].trimTail(to:7)
        m.refreshPlacedCaptions(in:&p,prior:hidden)
        try verifyStudio(rows(p).map(\.text) == ["第一句"],"T01 extending retains a hidden cue")
        for source in [true,false] {
            var x = long
            x.clips[0].usesSourceCaptions = source ? true : nil
            x.split(ids:[single.id],at:1)
            try verifyStudio(rows(x).map(\.text).joined() == "第一句第二句","T02 blade never doubles a source or mixed word")
            x.audioTracks[1].solo = true
            try verifyStudio(rows(x).isEmpty,"T03 solo excludes both caption origins")
            x.audioTracks[1].solo = false
            x.audioTracks[0].muted = true
            try verifyStudio(rows(x).isEmpty,"T03 mute excludes both caption origins")
            x.audioTracks[0].muted = false
            try verifyStudio(!rows(x).isEmpty,"T03 unmute restores both caption origins")
        }
        p = Project()
        p.assets = [a,b]
        p.sourceCaptions = [a.id:sheet,b.id:sheet]
        p.clips = [Clip(trackID:p.audioTracks[0].id,kind:.audio,assetID:a.id,start:0,duration:5.5),
                   Clip(trackID:p.audioTracks[1].id,kind:.audio,assetID:b.id,start:4,duration:6)]
        _ = m.composeSourceCaptions(in:&p,ids:Set(p.clips.map(\.id)))
        try verifyStudio(rows(p).map(\.text) == ["第一句","第二句"],"T04 simultaneous words do not swallow uncontested speech")
        p = Project()
        p.assets = [a,b,c]
        p.sourceCaptions = [a.id:SourceCaptions(cues:[cue("我觉得",0,0.5)],partial:false),
                            b.id:SourceCaptions(cues:[cue("窦包工作",0,0.5)],partial:false),
                            c.id:SourceCaptions(cues:[cue("很好用",0,0.5)],partial:false)]
        p.clips = [a,b,c,b].enumerated().map { i,asset in
            Clip(trackID:p.audioTracks[0].id,kind:.audio,assetID:asset.id,start:i == 3 ? 4 : Double(i)*0.5,duration:0.5)
        }
        _ = m.composeSourceCaptions(in:&p,ids:Set(p.clips.map(\.id)))
        m.mutate { $0 = p }
        guard let first = m.captionBlocks.first else { throw MCPToolError("missing timeline caption") }
        var legacy = p
        for i in legacy.clips.indices { legacy.clips[i].continuousCaptions = nil }
        let oldFile = try JSONEncoder().encode(legacy)
        let loaded = try JSONDecoder().decode(Project.self,from:oldFile)
        try verifyStudio(loaded == legacy && rows(loaded).map(\.text) == ["我觉得","窦包工作","很好用","窦包工作"],
                         "T17 opening a legacy project keeps original breaks across placements")
        try verifyStudio(first.parts.count == 3 && first.text == "我觉得窦包工作很好用","T06 one caption across three placements")
        m.setCaptionText(first,to:"我觉得豆包工作很好用")
        try verifyStudio(m.project.sourceCaptions?[b.id]?.words.first?.text == "豆包工作" &&
                         m.project.sourceCaptions?[a.id] == p.sourceCaptions?[a.id] &&
                         m.project.sourceCaptions?[c.id] == p.sourceCaptions?[c.id] &&
                         m.captionBlocks.last?.text == "窦包工作" && m.sourceDifferences.count == 1 &&
                         m.contentDocument(nil).words.map(\.text).joined() == "我觉得豆包工作很好用窦包工作",
                         "T06 only B receives a spelling edit and old uses keep their version")
        m.undo()
        try verifyStudio(m.project == p,"T06 undo a multi-source edit in one step")
        m.setCaptionText(first,to:"新的组合")
        try verifyStudio(m.project.sourceCaptions == p.sourceCaptions && rows(m.project).first?.text == "新的组合",
                         "T07 rewriting several recordings cannot modify original words")
        m.undo()
        let split = m.splitCaption(first,value:first.text,caret:3)
        try verifyStudio(split != nil && m.project.sourceCaptions == p.sourceCaptions && m.captionBlocks.first?.text == "我觉得",
                         "T07 manual break between recordings stays in this timeline")
        var word = cue("好处",1.45,2.1)
        word.revise("非常大的优势")
        try verifyStudio(word.from == 1.45 && word.until == 2.1 && word.words.count == 1 && word.shown == "非常大的优势",
                         "T07 expansion keeps the original spoken interval")
        var delayed = long
        var late = Clip(trackID:track,kind:.audio,assetID:b.id,start:7,duration:1)
        late.waitingForCaptions = true
        delayed.clips.append(late)
        delayed.sourceCaptions?[b.id] = p.sourceCaptions?[b.id]
        m.mutate { $0 = delayed }
        m.resolveWaitingCaptions()
        try verifyStudio(m.captionBlocks.last?.text == "窦包工作","T08 late source fills a waiting occurrence")
    }
}
