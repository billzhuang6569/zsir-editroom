import Foundation
import AVFoundation

extension SelfTest {
    static func checkLedger(_ m: EditorModel, draft: CutDraft, folder: URL) async throws {
        func expect(_ b: Bool, _ name: String) throws {
            guard b else { throw MCPToolError(name) }
            log("46A PASS " + name)
        }
        let slot = m.book.current.slot
        let original = m.project
        let key = UUID().uuidString
        let request = CutRequest(author: "test", tool: "apply_cut_draft", operation: key, fingerprint: draft.plan.digest)
        var stale = draft
        m.injectCutFailure = .beforeReplace
        let failed = try? await m.applyShortCut(stale, request: request)
        try expect(failed == nil && m.book.timelines.count == 1 && m.project == original, "E4 interrupted before replacement")
        m.injectCutFailure = .afterReplace
        let missing = try? await m.applyShortCut(stale, request: request)
        try expect(missing == nil && m.cutRecoveryPending, "D17 interrupted after replacement quarantines writes")
        let file = m.recoveryURL
        let ignored = try? await m.applyShortCut(stale,request:request)
        m.mutate { $0.clips.removeAll() }
        try expect(ignored == nil && m.project == original && m.pendingCutURL == file, "D17 writes blocked while recovery pending")
        m.recoverCut()
        try expect(!m.cutRecoveryPending && m.project.clips == draft.plan.clips &&
                   m.book.timelines.count == 2 && m.edits.results[request.key] != nil,
                   "D17 read existing recovery, no replay")
        let reopened = EditorModel(slot: UUID().uuidString, background:true)
        defer { reopened.forgetSlot() }
        func resume(_ model: EditorModel, from url: URL) throws {
            let doc = try JSONDecoder().decode(SavedDocument.self, from: Data(contentsOf: url))
            model.load(doc.project, url: nil, library: doc.library, edits: doc.edits)
        }
        try resume(reopened, from: file)
        let replay = try await reopened.applyShortCut(draft, request: request)
        let newSlot = reopened.book.current.slot
        let landed = reopened.project.clips
        try expect(newSlot != slot && replay.slot == newSlot && reopened.book.timelines.count == 2 &&
                   landed == draft.plan.clips, "D4 D18 replay after reopen has one result")
        let conflict = CutRequest(author:"test", tool:"apply_cut_draft", operation:key, fingerprint:"other")
        let wrong = try? await reopened.applyShortCut(draft, request:conflict)
        try expect(wrong == nil, "D5 conflicting operation")
        let another = CutRequest(author: "test", tool: "apply_cut_draft", operation: "different", fingerprint: draft.plan.digest)
        let again = try await reopened.applyShortCut(draft, request: another)
        try expect(again.id == replay.id && reopened.book.timelines.count == 2, "D4 distinct request same draft")
        let undo = CutRequest(author: "test",tool:"undo_round",operation:"u1",fingerprint:replay.id)
        let once = try await reopened.reverseCut(round: replay.id, redo: false, request:undo)
        let twice = try await reopened.reverseCut(round: replay.id, redo: false, request:undo)
        try expect(once == twice && reopened.book.current.slot == slot && reopened.project.clips == original.clips &&
                   reopened.book.timelines.count == 1, "D7 idempotent undo after reopen")
        try expect(reopened.project == original, "source exact including media bookmarks")
        let restored = EditorModel(slot: UUID().uuidString, background:true)
        defer { restored.forgetSlot() }
        try resume(restored, from: reopened.recoveryURL)
        _ = try await restored.reverseCut(round: replay.id, redo: true, request: .local("redo", replay.id))
        try expect(restored.book.current.slot == newSlot && restored.project.clips == landed, "D19 persistent redo with identical clip IDs")
        func waitForTab(_ count: Int) async throws {
            for _ in 0..<200 {
                if restored.book.timelines.count == count && !restored.cutInFlight { return }
                try await Task.sleep(for:.milliseconds(15))
            }
            throw MCPToolError("键盘历史未完成")
        }
        restored.switchTimeline(slot)
        restored.switchTimeline(newSlot)
        restored.undo()
        try await waitForTab(1)
        let sameUndo = try await restored.reverseCut(round:replay.id,redo:false,request:.local("undo_round","after key"))
        try expect(restored.project == original && sameUndo.slot == slot,"D19 Cmd-Z then idempotent round undo after tab return")
        restored.redo()
        try await waitForTab(2)
        try expect(restored.book.current.slot == newSlot && restored.project.clips == landed,"D19 Cmd-Shift-Z recreates exact edit")
        restored.mutate { $0.clips[0].fadeOut = 0.12 }
        let edited = restored.project
        let blocked = try? await restored.reverseCut(round: replay.id, redo:false, request:.local("undo_round", replay.id))
        try expect(blocked == nil && restored.project == edited &&
                   restored.changedCutLocation(replay.id) == edited.clips[0].start, "D8 locate and refuse to discard manual changes")
        restored.switchTimeline(slot)
        stale = try CutDraft.make(draft.recipe,in:draft.evidence)
        let late = try? await restored.applyShortCut(stale,request:.local("apply_cut_draft",stale.key))
        try expect(late == nil, "D6 stale tab / generation")
    }
}

extension SelfTest {
    static func interviewFixture(_ url: URL, transcript: Transcript? = nil) async throws -> EditorModel {
        let m = EditorModel(slot: UUID().uuidString,background:true)
        guard let a = await m.media.importFile(url), a.hasAudio, a.duration >= 10 else { throw MCPToolError("测试素材需至少十秒且有声音。") }
        let link = UUID()
        var p = Project()
        p.fps = 30
        p.assets = [a]
        // importFiles normally creates this bookmark after probing with MediaStore.
        // Without it, load() migrates a legacy project on reopen.
        p.assets[0].bookmark = Bookmark.make(a.path)
        let lines = transcript ?? Transcript(words: [
            .init(start:0.3,end:1.5,text:"这次只谈成本。"),
            .init(start:2,end:3,text:"只有成本下降，"),.init(start:3,end:4.8,text:"才能降价百分之十。"),
            .init(start:5.1,end:6.5,text:"开头要不变。"),
            .init(start:7,end:9.3,text:"只有成本下降，才可以降价百分之十。")
        ],language:"zh")
        var sound = Clip(trackID: p.audioTracks[0].id,kind:.audio,assetID:a.id,start:0,duration:a.duration,linkID:link)
        sound.captioned = true
        sound.captionTake = CaptionTake(id:UUID(),words:lines.words)
        p.clips = [Clip(trackID:p.videoTracks[0].id,kind:.video,assetID:a.id,start:0,duration:a.duration,linkID:link),sound]
        p.captions = CaptionTrack()
        m.mutate { $0 = p }
        return m
    }

    static func ledgerSuite(_ movie: URL) async throws {
        let m = try await interviewFixture(movie)
        defer { m.forgetSlot() }
        let e = try m.interviewEvidence(scope:.timeline)
        let d = try CutDraft.make(CutRecipe(blocks: e.whole(["c1","c2"]),maximumMs:45000),in:e)
        guard let id = m.project.assets.first?.id, let sound = m.media.runtimes[id] else { throw MCPToolError("主声缺失") }
        let available = sound.audioRange
        sound.audioRange = CMTimeRange(start:CMTime(value:20,timescale:1),duration:CMTime(value:1,timescale:1))
        let muted = try? await m.applyShortCut(d,request:.local("apply_cut_draft","invalid-audio"))
        sound.audioRange = available
        guard muted == nil && m.project == e.project && m.edits.results.isEmpty else { throw MCPToolError("错误接受静音结果") }
        log("46A PASS S4 reject present but out-of-range audio")
        try await checkLedger(m,draft:d,folder:movie.deletingLastPathComponent())
    }
}
