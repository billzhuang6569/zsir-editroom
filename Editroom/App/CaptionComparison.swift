import Foundation

extension SelfTest {
    /// Replay the exact same two takes. Never upload audio or modify an existing document.
    /// The only network step requires --review46 and uses the production review budget.
    static func compareCaptionBreaks(_ movie:URL,folder:URL,dir:URL) async throws {
        guard TestRuntime.background, TestRuntime.silent, CommandLine.arguments.contains("--selftest"),
              try FileManager.default.contentsOfDirectory(atPath:dir.path).isEmpty else { throw MCPToolError("Use an empty directory") }
        let m = EditorModel(slot:UUID().uuidString,background:true)
        defer { m.forgetSlot() }
        guard let asset = await m.media.importFile(movie), asset.hasAudio, asset.kind == .video else { throw MCPToolError("Video required") }
        var base = Project()
        base.fps = asset.fps
        base.assets = [asset]
        let link = UUID()
        base.clips = [Clip(trackID:base.videoTracks[0].id,kind:.video,assetID:asset.id,start:0,duration:asset.duration,linkID:link),
                      Clip(trackID:base.audioTracks[0].id,kind:.audio,assetID:asset.id,start:0,duration:asset.duration,linkID:link)]
        let plan = try RecognitionPlan.make(.timeline,in:base)
        var book = LibraryBook(name:"采访断句对照",timelines:[])
        var active:Project?
        var failures = 0
        func record(_ draft:Project,_ name:String,_ title:String) throws {
            let project = try plan.stage(draft,in:base).0
            let rows = CaptionLayout.blocks(project) { _ in nil }
            let doc = ContentDocument(project,assetID:nil){ _ in nil }
            let cues = try CaptionDelivery(project,projectID:m.cutStamp.projectID){ _ in nil }.lanes[0].manifest.cues
            guard !rows.isEmpty,rows.map(\.text) == cues.map(\.text),
                  zip(rows,rows.dropFirst()).allSatisfy({ $0.end <= $1.start+0.00001 }),
                  rows.allSatisfy({ $0.end > $0.start && $0.start >= 0 && $0.end <= asset.duration+0.001 }) else { throw MCPToolError("Invalid caption export") }
            let body = Dictionary(grouping:doc.words,by:\.paragraph).sorted { $0.key < $1.key }.map { CaptionText.join($0.value.map(\.text),prose:true) }
            let data:[[String:Any]] = rows.map { ["start":$0.start,"end":$0.end,"text":$0.text] }
            try JSONSerialization.data(withJSONObject:["rows":data,"body":body],options:.sortedKeys).write(to:dir.appendingPathComponent(name+".json"))
            try ZsirSubtitleExport.srt(cues).write(to:dir.appendingPathComponent(name+".srt"),atomically:true,encoding:.utf8)
            if let current = active { book.park(current) }
            book.timelines.append(.init(title:title))
            active = project
            log("PASS \(name) rows \(rows.count), paragraphs \(body.count)")
        }
        for name in ["local","doubao"] {
            let title = name == "local" ? "本机" : "豆包"
            let raw = try JSONDecoder().decode(Transcript.self,from:Data(contentsOf:folder.appendingPathComponent(name+".json")))
            var ref = CaptionReference()
            ref.service = name == "local" ? .device : .flash
            let draft = try plan.draft(RecognitionPlan.placed(raw.words,in:plan.ranges[0]),reference:ref)
            try record(draft,name,title+" · 自动")
            if CommandLine.arguments.contains("--review46") {
                let windows = CaptionReview.windows(draft,targets:plan.targets)
                log("Review \(name) candidates \(windows.map { $0.index+1 })")
                do {
                    let (checked,count) = try await CaptionReview.run(draft,targets:plan.targets)
                    guard count > 0 && count <= 12 else { throw MCPToolError("no eligible windows") }
                    log("PASS Codex reviewed \(count) cues")
                    try record(checked,name+"-agent",title+" · Codex 复核")
                } catch {
                    log("Review failed \(name) \(type(of:error))")
                    failures += 1
                }
            }
        }
        guard failures == 0,let current = active,book.valid else { throw MCPToolError("Incomplete comparison") }
        let url = dir.appendingPathComponent("采访断句对照.room")
        try PreparedCutFile.save(SavedDocument(project:current,library:book),to:url,named:true)
        try verifySpeechBook(url)
        TestRuntime.verify()
    }
}
