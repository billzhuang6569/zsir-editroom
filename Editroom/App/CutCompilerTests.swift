import Foundation

extension SelfTest {
    static func checkCutCompiler() throws {
        func check(_ value: Bool, _ name: String) throws {
            guard value else { throw MCPToolError(name) }
            log("46A PASS " + name)
        }
        let ntsc = CutTime(30000.0 / 1001.0), thirty = CutTime(30)
        try check(try ntsc.cap(45000) == 1348 && thirty.cap(45000) == 1350, "D2 R7 R8 exact frame limits")
        try check(ntsc.samples(107892) == 172799827 && thirty.samples(1350) == 2160000, "D12 absolute audio sample boundaries")
        var p = Project()
        p.fps = 30
        let a = MediaAsset(path: "/fixture/only.mov", name: "访谈", kind: .video, duration: 120, width: 320, height: 180, fps: 30, hasAudio: true)
        let link = UUID()
        p.assets = [a]
        p.clips = [Clip(trackID: p.videoTracks[0].id, kind: .video, assetID: a.id, start: 0, duration: 120, linkID: link),
                   Clip(trackID: p.audioTracks[0].id, kind: .audio, assetID: a.id, start: 0, duration: 120, linkID: link)]
        let t = Transcript(words: [
            .init(start: 1, end: 2, text: "开头。"), .init(start: 2.1, end: 3, text: "只有成本下降，"),
            .init(start: 3, end: 3.3, text: "嗯"), .init(start: 3.5, end: 5.1, text: "才能降价百分之十。"),
            .init(start: 6, end: 8, text: "结尾。"), .init(start: 12, end: 16, text: "只有成本下降，才能降价百分之十。"),
            .init(start: 17, end: 19, text: "降价百分之十。"), .init(start: 21, end: 22, text: "开头。")
        ], language: "zh")
        func source(_ project: Project, _ transcript: Transcript) throws -> InterviewEvidence {
            try InterviewEvidence(project: project, doc: ContentDocument(project, assetID: nil) { _ in transcript },
                                  scope: .timeline, stamp: .fixture)
        }
        let input = try source(p, t)
        let raw = input.candidates
        try check(raw.count == 6 && input.hits("开头").map(\.id) == ["c1","c6"], "S2 repeated speech is addressable")
        var blocks = try input.whole(["c1","c2","c3"])
        blocks[0].joinAfter = CutJoin(kind: "between", targetMs: 200, reason: "试留停顿")
        let recipe = CutRecipe(blocks: blocks, maximumMs: 45000, required: ["只有成本下降", "百分之十"])
        let first = try CutCompiler.compile(recipe, in: input)
        let again = try CutCompiler.compile(recipe, in: input)
        try check(first.digest == again.digest && first.total == again.total && first.clips.map(\.id) != again.clips.map(\.id), "D1 deterministic digest with fresh IDs")
        try check(first.warnings.contains("join_clamped") && first.segments[0].frames == 33, "D13 one shared three-frame gap counted once")
        var replaced = recipe
        replaced.blocks[1] = try input.whole(["c4"])[0].named(blocks[1].segmentID)
        let second = try CutCompiler.compile(replaced, in: input, previous: first)
        try check(second.segments.map(\.difference) == ["unchanged", "replaced", "shifted_only"], "D3 S5 target-only edit with shifted suffix")
        let fresh = try CutDraft.make(CutRecipe(blocks: input.whole(["c1","c2"]),maximumMs:45000),in:input)
        var updated = fresh.recipe
        updated.locked = ["s1"]
        updated.blocks[1] = try input.whole(["c4"])[0].named("s2")
        let revision = try CutDraft.make(updated,in:input,replacing:fresh)
        try check(revision.plan.segments[0].intervals == fresh.plan.segments[0].intervals &&
                  revision.plan.digest == CutCompiler.compile(revision.recipe,in:input).digest,
                  "E1 regression locked lead retains its original breath")
        var cut = recipe
        let word = input.ids[2]
        cut.blocks[1].exclude = [.init(range: .init(first: word, last: word), reason: "口误",
                                       join: .init(kind: "filler", targetMs: 120, reason: "自然"))]
        let shortened = try CutCompiler.compile(cut, in: input)
        try check(!shortened.segments[1].text.contains("嗯") && shortened.clips.count == 8, "D14 remove filler without changing the voice pair")
        let envelope = CutSelection(schemaVersion: 1, resultSetID: input.resultSet, blocks: cut.blocks)
        let wire = try JSONSerialization.jsonObject(with: JSONEncoder().encode(envelope)) as! [String: Any]
        try check(try CutSelection.parse(wire) == envelope, "v1 roundtrip")
        var invalid = wire; invalid["confirmed"] = true
        try check((try? CutSelection.parse(invalid)) == nil, "reject invented permissions")
        replaced.blocks[1] = try input.whole(["c5"])[0].named(blocks[1].segmentID)
        try check((try? CutCompiler.compile(replaced, in: input, previous: first)) == nil, "R3 R5 protect meaning")
        var restricted = recipe
        restricted.maximumMs = 500
        try check(try !CutCompiler.compile(restricted, in: input).canApply, "R4 over-limit audition only")
        var changed = t
        changed.words[1].text = "更正"
        let corrected = try source(p, changed)
        try check(corrected.ids[1] != input.ids[1] && corrected.ids[4] == input.ids[4], "D9 unchanged words retain identity")
        p.videoTracks[0].locked = true
        try check((try? CutCompiler.compile(recipe, in: source(p, t))) == nil, "D16 locked track")
        p.videoTracks[0].locked = false
        p.clips[0].speed = 1.1
        try check((try? CutCompiler.compile(recipe, in: source(p, t))) == nil, "D15 unsupported mapping")
        p.audioTracks[0].muted = true
        try check((try? source(p,t)) == nil, "S6 no speech on muted track")
    }
}
