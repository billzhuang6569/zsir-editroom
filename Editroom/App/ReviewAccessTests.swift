import Foundation

extension SelfTest {
    static func checkReviewAccess() async throws {
        let m = EditorModel(slot:UUID().uuidString,background:true)
        defer { m.forgetSlot() }
        let client = MCPServer.Client(id:"review-64",name:"Review test",lastSeen:Date())
        func run(_ name:String,_ args:[String:Any] = [:]) async throws -> [String:Any] {
            let result = try await MCPTools.call(name,args,model:m,client:client)
            guard let raw = result.first?["text"] as? String,
                  let data = try JSONSerialization.jsonObject(with:Data(raw.utf8)) as? [String:Any] else { throw MCPToolError("bad response") }
            return data
        }
        var p = Project()
        p.captions = CaptionTrack()
        let words:[Transcript.Word] = [.init(start:0.4,end:1.3,text:"窦包工作")]
        let sheet = SourceCaptions(cues:[SpeechCue(words:words)],partial:false)
        for n in 0...1 {
            let a = MediaAsset(path:"/nonexistent/review-\(n).mov",name:"test",kind:.video,duration:10,width:640,height:360,fps:30,hasAudio:true)
            p.assets.append(a)
            for _ in 0...1 {
                var c = Clip(trackID:p.audioTracks[0].id,kind:.audio,assetID:a.id,start:Double(p.clips.count)*3,duration:3)
                _ = sheet.bind(to:&c,fps:30)
                p.clips.append(c)
            }
            var revised = sheet
            revised.cues[0].words[0].text = n == 0 ? "豆包工作" : "第二版"
            revised.recordChanges(since:sheet)
            if p.sourceCaptions == nil { p.sourceCaptions = [:] }
            p.sourceCaptions?[a.id] = revised
        }
        m.mutate { $0 = p }
        let base = m.project
        let first = m.captionBlocks[0]
        m.setCaptionText(first,to:"别的产品")
        try verifyStudio(m.project.sourceCaptions == base.sourceCaptions && m.captionBlocks.first?.text == "别的产品",
                         "T06 simultaneous changes to a stale word remain local")
        guard let safe = m.captionReviews().first(where:{ !$0.conflict }) else { throw MCPToolError("no safe review") }
        m.finishReview(safe,all:true)
        try verifyStudio(m.captionBlocks[0].text == "别的产品" && m.captionBlocks[1].text == "豆包工作",
                         "T10 update all skips divergent occurrence")
        m.undo(); m.undo()
        var branch = base
        branch.sourceCaptions?[p.assets[0].id] = sheet
        m.mutate { $0 = branch }
        let duplicate = Array(m.captionBlocks.prefix(2))
        var draft = m.project
        draft.setCaptionText(duplicate[0],to:"甲")
        draft.setCaptionText(duplicate[1],to:"乙")
        m.mirrorOriginalEdits(duplicate,in:&draft)
        try verifyStudio(draft.sourceCaptions == branch.sourceCaptions,"T06 conflicting corrections in one batch do not depend on order")
        m.undo()
        let rows = m.captionReviews()
        try verifyStudio(rows.count == 4 && m.availableReviews(rows[0]) == 2,"T10 two independent source batches")
        func checkExport(_ text:String,_ missing:String) throws {
            let d = try CaptionDelivery(m.project,model:m)
            let srt = ZsirSubtitleExport.srt(d.lanes[0].manifest.cues)
            let ass = d.ass()
            try verifyStudio(srt.contains(text) && ass.contains(text) && !srt.contains(missing) && !ass.contains(missing) &&
                m.captionBlocks.first?.text == text && d.current(0.8).count == 1,"T18 only accepted text in SRT, ASS, preview")
        }
        try checkExport("窦包工作","豆包工作")
        m.finishReview(rows[1],accept:false)
        try verifyStudio(m.captionReviews().count == 3,"T09 ignore one occurrence")
        let roundTrip = try JSONDecoder().decode(Project.self,from:JSONEncoder().encode(m.project))
        try verifyStudio(roundTrip.ignoredSourceReviews == m.project.ignoredSourceReviews,"T17 persisted dismissal")
        m.finishReview(rows[0],all:true)
        try verifyStudio(m.captionBlocks.map(\.text) == ["豆包工作","窦包工作","窦包工作","窦包工作"],"T10 dismissed and other source untouched")
        try checkExport("豆包工作","第二版")
        m.undo(); m.undo()
        try verifyStudio(m.project == base,"T10 undo batch and dismissal")
        let invalid = try? MCPTools.recognitionSelection(["clip_ids":["bad"],"cue_ids":["1"]])
        try verifyStudio(invalid == nil,"T12 reject ambiguous scope")
        let list = try await run("get_caption_changes")
        guard let groups = list["groups"] as? [[String:Any]],groups.count == 4,
              let id = groups.first?["change_id"] as? String else { throw MCPToolError("T10 missing groups") }
        let args:[String:Any] = ["change_id":id,"action":"accept","all":true,"operationID":"review-batch",
            "expectedProjectID":m.cutStamp.projectID,"expectedTimelineSlot":m.book.current.slot]
        _ = try await run("resolve_caption_change",args)
        let applied = m.project, revision = m.cutStamp
        _ = try await run("resolve_caption_change",args)
        try verifyStudio(m.project == applied && m.cutStamp == revision && m.captionReviews().count == 2 &&
            m.captionBlocks.map(\.text) == ["豆包工作","豆包工作","窦包工作","窦包工作"],"T16 repeat MCP idempotent")
        let expired = try? m.preparedReview(rows[0],accept:true,all:true)
        try verifyStudio(expired == nil,"T10 old suggestion cannot overwrite subsequent edits")
        log("PASS T09/T10/T12/T16/T17/T18 batch isolation, dismiss, undo, MCP replay, SRT and ASS")
    }
}

extension SelfTest {
    /// One hour in NTSC frames. The expected time is computed directly from
    /// frame counts and rational speeds, independent of the production mapping.
    static func checkHourTranscript() throws {
        var middle = SpeechCue(words:[.init(start:0,end:1,text:"这是"),.init(start:1,end:1.5,text:"好处"),.init(start:1.5,end:2,text:"之一")])
        middle.revise("这是非常大的优势之一")
        try verifyStudio(middle.words[1].text == "非常大的优势" && middle.words[2].text == "之一","T07 middle expansion leaves next word untouched")
        var p = Project()
        p.fps = 30_000.0/1_001
        p.captions = CaptionTrack()
        let a = MediaAsset(path:"/offline/clock.mov",name:"clock",kind:.video,duration:10,width:640,height:360,fps:p.fps,hasAudio:true)
        p.assets = [a]
        let sheet = SourceCaptions(cues:[SpeechCue(words:[.init(start:1.001,end:1.5015,text:"同步")])],partial:false)
        let then = ProcessInfo.processInfo.systemUptime
        var expected:[Double] = []
        for n in 0..<1200 {
            let speed = [0.5,1.0,2.0][n%3]
            let anchor = 90*n
            var clip = Clip(trackID:p.audioTracks[0].id,kind:.audio,assetID:a.id,start:p.snapFrame(Double(anchor)/p.fps),
                            duration:90/p.fps,speed:speed)
            guard sheet.bind(to:&clip,fps:p.fps) else { throw MCPToolError("T16 bind") }
            p.clips.append(clip)
            expected.append(Double(anchor+[60,30,15][n%3])*1_001/30_000)
        }
        let rows = CaptionLayout.blocks(p){ _ in nil }
        let maxError = zip(rows,expected).map { abs($0.start-$1)*p.fps }.max() ?? .infinity
        let end = ProcessInfo.processInfo.systemUptime
        try verifyStudio(rows.count == 1200 && maxError <= 1 && rows.allSatisfy { $0.words.first?.source == 1.001 },
                         "T16 1200 variable speed placements at 30000/1001 fps, max drift \(maxError) frames")
        p.setCaptionText(rows[600],to:"校对")
        let updated = CaptionLayout.blocks(p){ _ in nil }
        let done = ProcessInfo.processInfo.systemUptime
        try verifyStudio(updated.count == 1200 && updated[600].text == "校对" && updated[599] == rows[599] && updated[601] == rows[601],
                         "T18 adjacent occurrences unchanged")
        log("T18 synthetic hour projection \(Int((end-then)*1000)) ms; edit with full projection \(Int((done-end)*1000)) ms")
    }
}
