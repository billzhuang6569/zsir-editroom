import Foundation

extension SelfTest {
    /// The published R1–R8 cases are input, not a success fixture. Keep exact durations,
    /// including the single frame by which c4 differs from the valid c2 take.
    private struct RevisionFixture: Decodable {
        struct Seed: Decodable {
            struct Lead: Decodable { let segmentID: String; let sourceFrames, recordFrames: [Int]; let hasRetake: Bool }
            struct Target: Decodable { let segmentID: String; let recordFrames: [Int] }
            struct Row: Decodable { let id, quote: String; let durationFrames: Int }
            let fps: [Int]
            let maximumDurationMs, draftVersion: Int
            let lockedFirst: Lead
            let target: Target
            let candidates: [Row]
        }
        struct Trial: Decodable { let id: String; let replacement: String?; let totalFrames: Int?; let fps: [Int]? }
        let title: String
        let fixture: Seed
        let cases: [Trial]
    }

    static func frameFixture(_ parts: [(Int,Int,String)], fps: Double = 30) throws -> InterviewEvidence {
        var p = Project()
        p.fps = fps
        let a = MediaAsset(path:"/fixture/interview.mov",name:"机位",kind:.video,duration:300,width:320,height:180,fps:fps,hasAudio:true)
        let pair = UUID()
        p.assets = [a]
        p.clips = [Clip(trackID:p.videoTracks[0].id,kind:.video,assetID:a.id,start:0,duration:a.duration,linkID:pair),
                   Clip(trackID:p.audioTracks[0].id,kind:.audio,assetID:a.id,start:0,duration:a.duration,linkID:pair)]
        let owner = p.clips[1].id.uuidString + "/" + a.id.uuidString
        var doc = ContentDocument(p,assetID:nil) { _ in nil }
        for (i,part) in parts.enumerated() {
            let (start,count,text) = part, time = Double(start)/fps
            let us = Int64((time * 1e6).rounded())
            doc.words.append(.init(id:"\(owner):us\(us)",text:text,start:time,end:Double(start+count)/fps,uses:[time],space:false,
                                   paragraph:i,marks:[],owner:owner,anchor:us,legacyKey:""))
        }
        return try InterviewEvidence(project:p,doc:doc,scope:.timeline,stamp:.fixture)
    }

    static func revisionSuite(_ url: URL) throws {
        let tests = try JSONDecoder().decode(RevisionFixture.self,from:Data(contentsOf:url))
        let f = tests.fixture, lead = f.lockedFirst, target = f.target
        guard tests.cases.map(\.id) == (1...8).map({ "R\($0)" }), f.fps == [30,1], lead.hasRetake else { throw MCPToolError("revision-cases input") }
        var rows: [(Int,Int,String)] = [(lead.sourceFrames[0],lead.sourceFrames[1]-lead.sourceFrames[0],"这次说利润，不对，我再说一遍，这次只谈成本。")]
        var start = 660
        for c in f.candidates { rows.append((start,c.durationFrames,c.quote)); start += c.durationFrames + 60 }
        rows.append((start,target.recordFrames[1]-target.recordFrames[0],"只有成本下降，嗯，我们才能降价百分之十。"))
        let e = try frameFixture(rows)
        let seed = CutRecipe(blocks:try e.whole(["c1","c6"]),maximumMs:f.maximumDurationMs,
                             required:["成本下降","降价百分之十"],locked:[lead.segmentID])
        let v = try CutDraft.make(seed,in:e)
        let d = CutDraft(id:v.id,version:f.draftVersion,recipe:v.recipe,plan:v.plan,evidence:e,heard:["s1","s2"])
        guard d.plan.total == target.recordFrames[1], d.plan.segments[1].recordIn == target.recordFrames[0] else { throw MCPToolError("R fixture") }
        func attempt(_ replacement: String?) throws -> InterviewTurn {
            let t = InterviewTurn(evidence:e,prompt:tests.title+(replacement == nil ? "" : "，换成我选的候选"),base:d)
            _ = try t.call("get_context",[:])
            _ = try t.call("search_segments",["query":"降价"])
            if let replacement {
                _ = try t.call("revise_cut_draft",["segmentID":target.segmentID,"candidateID":replacement])
            }
            return t
        }
        for test in tests.cases {
            switch test.id {
            case "R1":
                for _ in 0..<10 {
                    let t = try attempt(nil)
                    guard t.intent.queryOnly, t.visible.map(\.id).prefix(4) == f.candidates.map(\.id)[...],
                          (try? t.call("revise_cut_draft",["segmentID":"s2","candidateID":"c2"])) == nil,
                          !t.produced, t.draft?.key == d.key else { throw MCPToolError("R1 unrequested write") }
                }
                log("46A PASS R1 choices only 10/10")
            case "R2","R4":
                guard let next = try attempt(test.replacement).draft, next.version == d.version+1, !next.isPreviewed,
                      next.plan.segments.first?.intervals == d.plan.segments.first?.intervals,
                      next.plan.segments.first?.risks.contains(where:{ $0.contains("改口") }) == true,
                      next.plan.segments.map(\.difference) == ["unchanged","replaced"],
                      next.plan.total == (test.id == "R2" ? 1350 : 1351),
                      next.plan.canApply == (test.id == "R2") else { throw MCPToolError(test.id + " boundary") }
                log("46A PASS \(test.id) \(next.plan.total)f newSeam=true lockedRetake=true applyByDuration=\(next.plan.canApply)")
            case "R3","R5":
                do { _ = try attempt(test.replacement); throw MCPToolError("unprotected " + test.id) }
                catch let failure as MCPToolError where failure.message.contains("must_keep_missing") {
                    log("46A PASS \(test.id) rejected missing premise or changed number")
                }
            case "R6":
                // A second check against a live edit is part of ledgerSuite.
                var stamp = e.stamp
                stamp.revision += 1
                let modified = try InterviewEvidence(project:e.project,doc:e.doc,scope:.timeline,stamp:stamp)
                do { _ = try CutDraft.make(seed,in:modified,replacing:d); throw MCPToolError("R6 stale source") }
                catch let failure as MCPToolError where failure.message.contains("stale") { log("46A PASS R6 revision changed") }
            case "R7","R8":
                guard let rate = test.fps, let frames = test.totalFrames else { throw MCPToolError("R7 R8 fps") }
                let q = try frameFixture([(0,frames,"完整未截短。")],fps:Double(rate[0])/Double(rate[1]))
                let plan = try CutCompiler.compile(.init(blocks:q.whole(["c1"]),maximumMs:f.maximumDurationMs),in:q)
                guard plan.total == frames, plan.limit == 1348, plan.canApply == (test.id == "R7") else { throw MCPToolError(test.id) }
                log("46A PASS \(test.id) D2 30000/1001 \(frames)f limit=1348")
            default: throw MCPToolError("Unknown revision case")
            }
        }
        let three = try frameFixture([(0,360,"先说背景。"), (360,450,"原来的观点。"),(810,390,"最后结论。"),(1200,540,"更完整的新观点。")])
        let first = try CutDraft.make(.init(blocks:three.whole(["c1","c2","c3"]),maximumMs:45000),in:three)
        let edit = InterviewTurn(evidence:three,prompt:"第一段不动，只换第二段，换成第四条。",base:first,visible:three.candidates)
        _ = try edit.call("get_context",[:])
        _ = try edit.call("revise_cut_draft",["segmentID":"s2","candidateID":"c4"])
        guard let changed = edit.draft, changed.plan.total == 1290, first.plan.total == 1200,
              changed.plan.segments.map(\.recordIn) == [0,360,900],
              changed.plan.segments.map(\.frames) == [360,540,390],
              changed.plan.segments.map(\.difference) == ["unchanged","replaced","shifted_only"],
              changed.plan.segments.last?.intervals == first.plan.segments.last?.intervals else { throw MCPToolError("D3") }
        var locked = changed.recipe
        locked.locked.append("s3")
        guard (try? CutDraft.make(locked,in:three,replacing:first)) == nil else { throw MCPToolError("suffix lock") }
        log("46A PASS D3 12+15+13 → 12+18+13 unchanged/replaced/shifted_only; suffix lock rejects")
    }
}

extension SelfTest {
    static func checkInterviewBoundaries() throws {
        func expect(_ ok: Bool, _ label: String) throws {
            guard ok else { throw MCPToolError(label) }
            log("46A PASS " + label)
        }
        let breath = try frameFixture([(0,390,"我们联合上游供应商，"),(390,120,"本地伙伴一起验证"),
                                       (531,375,"所以瓶颈在协同"),(924,120,"还要一起测试。")])
        try expect(breath.candidates.map(\.text) == ["我们联合上游供应商，本地伙伴一起验证","所以瓶颈在协同还要一起测试。"],
                   "S3 long answer chooses breath and sentence over comma and weak pause")
        let answer = try frameFixture([(0,450,"采访者谈到不同的选择，"),(450,120,"我们可以按任务难度选择。")])
        let answerOnly = answer.hits("难度")
        try expect(answerOnly.count == 1 && answerOnly.first?.text == "我们可以按任务难度选择。",
                   "S3 complete answer after a long question stays addressable")
        let split = try frameFixture([(0,390,"除了产品团队，"),(390,419,"设计师也参与了调研。")])
        let clues = InterviewTurn(evidence:split,prompt:"只找原话")
        _ = try clues.call("get_context",[:])
        let visible = try clues.call("search_segments",[:])["items"] as? [[String:Any]]
        try expect(visible?.first?["connectAfter"] as? Bool == true && visible?.last?["connectBefore"] as? Bool == true,
                   "S2 warn about a forced split in search results")
        func continuityRisk(_ ids: [String]) throws -> [String] {
            let plan = try CutCompiler.compile(.init(blocks:split.whole(ids),maximumMs:45000),in:split)
            return plan.segments.flatMap(\.risks).filter { $0.contains("前文") || $0.contains("下文") }
        }
        let startRisk = try continuityRisk(["c2"]), endRisk = try continuityRisk(["c1"])
        let together = try continuityRisk(["c1","c2"])
        try expect(startRisk.count == 1 && endRisk.count == 1 && together.isEmpty,
                   "S4 review only a disconnected clause")
        let trimmed = try InterviewEvidence(project:split.project,doc:split.doc,scope:.range(13,27),stamp:.fixture)
        try expect(!trimmed.needsContext(at:1),"S2 never infer context beyond a selection")
        try expect(InterviewIntent.pick("用第二条。") == 1 && InterviewIntent.pick("换成第十一条") == 10 &&
                   InterviewIntent.pick("用第二条，不要提问") == nil && InterviewIntent.pick("第0条") == nil,
                   "S5 exact candidate follow-up only")
        try expect(InterviewIntent("第一段不动，只换第二段。").targetIndex == 1 &&
                   InterviewIntent("只查不改，找受访者说“就这版”的位置。").queryOnly,
                   "S1 user request distinguished from quoted speech")
        try expect(InterviewIntent.removal("删掉第二段。")?.index == 1 &&
                   InterviewIntent.removal("把第3段移除，其他不动。")?.index == 2 &&
                   InterviewIntent.removal("删掉第二段的一个嗯。") == nil &&
                   InterviewIntent.removal("先别删掉第二段。") == nil &&
                   InterviewIntent.removal("只查他说的「删掉第二段」。") == nil &&
                   InterviewIntent.removal("删掉第二段，顺便删掉第四段") == nil,
                   "S5 only explicit whole segment removal")
        let three = try frameFixture([(0,30,"开场。"),(45,33,"观点。"),(92,32,"收尾。")])
        var protected = CutRecipe(blocks:try three.whole(["c1","c2","c3"]),maximumMs:10000,locked:["s3"])
        let lockedEnd = try CutDraft.make(protected,in:three)
        try expect((try? lockedEnd.removing(segmentID:"s2")) == nil &&
                   (try? lockedEnd.removing(segmentID:"s3")) == nil, "S5 deleting cannot move or drop a lock")
        protected.locked = []
        protected.required = ["观点"]
        let anchored = try CutDraft.make(protected,in:three)
        try expect((try? anchored.removing(segmentID:"s2")) == nil,"S5 deleting cannot drop required words")
        let filler = try frameFixture([(0,30,"只有成本下降，"),(36,12,"嗯，"),(54,24,"我们才会"),(78,42,"降价百分之十。")])
        var take = try filler.whole(["c1"])[0]
        take.exclude = [.init(range:.init(first:filler.ids[1],last:filler.ids[1]),reason:"无意义停顿",
                               join:.init(kind:"filler",targetMs:120,reason:"保留短气口"))]
        let clean = try CutCompiler.compile(.init(blocks:[take],maximumMs:10000,required:["只有成本下降","百分之十"]),in:filler)
        try expect(clean.segments[0].text == "只有成本下降，我们才会降价百分之十。" &&
                   !clean.segments[0].intervals.contains(where:{ $0.overlaps(36..<48) }),
                   "S3 remove only 嗯, preserving conditional and exact percentage")
        let e = try frameFixture([(0,30,"前提"),(30,24,"就是"),(54,45,"不"),(99,60,"能少。"),(200,35,"重来。")])
        var block = try e.whole(["c1"])[0]
        let join = CutJoin(kind:"filler",targetMs:120,reason:"停顿")
        func remove(_ word: String) -> CutExclusion {
            .init(range:.init(first:word,last:word),reason:"多余",join:join)
        }
        for i in [1,2] {
            block.exclude = [remove(e.ids[i])]
            try expect((try? CutCompiler.compile(.init(blocks:[block],maximumMs:45000),in:e)) == nil,
                       "S3 protect “\(e.doc.words[i].text)” even when marked filler")
        }
        block.exclude = []
        block.joinAfter = .init(kind:"emphasis",targetMs:600,reason:"强调")
        let ending = try e.whole(["c2"])[0].named("s2")
        let emphatic = try CutCompiler.compile(.init(blocks:[block,ending],maximumMs:45000),in:e)
        try expect(emphatic.segments[0].risks.contains(where:{ $0.contains("强调") }) &&
                   emphatic.warnings.contains("possible_retake"),"S4 emphasis and possible retake marked")
        var doc = e.doc
        doc.words[1].text = "呃"
        doc.words[1].start += 0.012
        doc.words[0].end = doc.words[1].start
        let edge = try InterviewEvidence(project:e.project,doc:doc,scope:.timeline,stamp:e.stamp)
        var coframe = try edge.whole(["c1"])[0]
        coframe.exclude = [remove(edge.ids[1])]
        try expect((try? CutCompiler.compile(.init(blocks:[coframe],maximumMs:45000),in:edge)) == nil,
                   "D14 S4 reject coframe filler removal")
        doc.words[0].text = "第一句。"
        let contiguous = try InterviewEvidence(project:e.project,doc:doc,scope:.timeline,stamp:e.stamp)
        let ab = try CutCompiler.compile(.init(blocks:contiguous.whole(["c1","c2"]),maximumMs:45000),in:contiguous)
        try expect(ab.total == 159 && ab.segments[0].intervals == [0..<31] &&
                   ab.segments[1].intervals == [31..<159],"D12 fractional shared edge counted once")
        let jump = try CutCompiler.compile(.init(blocks:contiguous.whole(["c1","c3"]),maximumMs:45000),in:contiguous)
        try expect(jump.warnings.contains("preserve_unavailable"),"D13 nonadjacent preserve warning")
        for mode in ["freeze","reverse","transition"] {
            var changed = e.project
            if mode == "freeze" { changed.clips[0].freeze = true }
            if mode == "reverse" { changed.clips[0].reversed = true }
            if mode == "transition" { changed.clips[0].transitionIn = Transition() }
            let input = try InterviewEvidence(project:changed,doc:e.doc,scope:e.scope,stamp:e.stamp)
            do {
                _ = try CutCompiler.compile(.init(blocks:input.whole(["c1"]),maximumMs:45000),in:input)
                throw MCPToolError("D15 unexpectedly accepted \(mode)")
            } catch let error as MCPToolError where error.message.contains("unsupported_mapping") {
                log("46A PASS D15 reject \(mode)")
            }
        }
        var project = e.project
        let first = [Transcript.Word(start:1,end:1.33,text:"我"),.init(start:1.4,end:1.9,text:"想"),.init(start:2,end:2.7,text:"说。")]
        project.captions = CaptionTrack()
        let voice = project.clips[1].id
        let id = project.assets[0].id
        _ = project.applyMix(first,targets:[voice])
        let original = ContentDocument(project,assetID:nil) { _ in nil }
        let ids = InterviewEvidence.tokens(original)
        try original.format(2..<3,"bold",in:&project)
        let moved = [Transcript.Word(start:1.03,end:1.32,text:"我"),.init(start:1.45,end:1.92,text:"要"),
                     .init(start:2.03,end:2.72,text:"说。")]
        _ = project.applyMix(moved,targets:[voice])
        let reopened = try JSONDecoder().decode(Project.self,from:JSONEncoder().encode(project))
        let current = ContentDocument(reopened,assetID:nil) { _ in nil }
        let again = InterviewEvidence.tokens(current)
        try expect(again.count == 3 && ids[0] == again[0] && ids[1] != again[1] && ids[2] == again[2] &&
                   current.words[2].marks == ["bold"] && abs(current.words[2].start-2.03) < 0.001,
                   "D9 mix re-ASR jitter + changed word + style + reopen")
        let before = ContentDocument(project,assetID:id) { _ in Transcript(words:first,language:"zh") }
        let after = ContentDocument(project,assetID:id) { _ in Transcript(words:Transcript.carryingAnchors(moved,from:first),language:"zh") }
        try expect(InterviewEvidence.tokens(before)[0] == InterviewEvidence.tokens(after)[0] &&
                   (try? ContentSelection(before,0..<1).checked(in:after)) == nil,"D9 source identity retained but stale times rejected")
        let ambiguous = [first[0],first[0]]
        let copies = Transcript.carryingAnchors(ambiguous,from:[first[0]])
        try expect(copies.allSatisfy { ($0.identityUs ?? 0) < 0 },"D9 ambiguous repetitions not reused")
        let limited = try InterviewEvidence(project:e.project,doc:e.doc,scope:.range(0,5.3),stamp:.fixture)
        let query = InterviewTurn(evidence:limited,prompt:"只查不改，列出前提。")
        _ = try query.call("get_context",[:])
        let response = try query.call("search_segments",[:])
        let rows = response["items"] as? [[String:Any]]
        try expect(rows?.count == 1 && rows?.first?["after"] == nil &&
                   (try? query.call("select_content",["candidateIDs":["c2"]])) == nil &&
                   (try? query.call("create_cut_draft",["candidateIDs":["c1"]])) == nil,"S1 S2 no context leak across range or query-only draft")
        // These are *different units* and separate checks on known synthetic timing,
        // not an ASR provider or an external editor readback.
        let boundaryError = max(abs(ab.segments[0].frames-30),abs(ab.segments[1].frames-129))
        let locationError = abs(contiguous.candidates[1].start-1.012)
        let projectionError = abs(ab.total - 159)
        try expect(boundaryError <= 2 && locationError < 0.5 && projectionError == 0,
                   "D20 fixture only: edge=\(boundaryError)f location=\(locationError)s projection=\(projectionError)f external=untested")
    }
}
