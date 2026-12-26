import AppKit
import SwiftUI

extension SelfTest {
    /// A new reply may refer to a list without becoming its owner. Historical
    /// deliveries have no reusable write authorization.
    private static func checkTurnDeliveries(_ url:URL) async throws {
        let m = try await interviewFixture(url,transcript:agentTranscript)
        defer { m.forgetSlot() }
        let e = try m.interviewEvidence(scope:.timeline)
        let s = m.interview, base = m.project
        defer { s.reset() }
        let selected = try ["c2","c5","c7"].map(e.candidate)
        try s.present(selected,in:e,prompt:agentPrompt)
        guard let first = s.board else { throw AgentBoard.stale }
        let owner = s.messageID
        s.beginMessage("这一段说了什么？",context:AgentTurnContext(m))
        let note = "**受访者**解释了使用感受。"
        s.answer(note,to:s.promptText)
        s.movePick(first.order[2],before:0,on:m)
        let reordered = [selected[2],selected[0],selected[1]]
        try verifyStudio(s.history.first?.delivery?.rows.map(\.candidate) == reordered &&
                         s.currentMessage.delivery == nil && s.boardMessageID == owner && s.reply == note,
                         "dragging an older answer updates only its own delivery")
        s.beginMessage("保留两段",context:AgentTurnContext(m))
        try s.present(Array(reordered.prefix(2)),in:e,prompt:s.promptText)
        try s.recall(owner,on:m)
        guard let recalled = s.board else { throw AgentBoard.stale }
        try verifyStudio(s.history.map { $0.delivery?.rows.count ?? 0 } == [3,0,2] &&
                         recalled.rows.map(\.candidate) == reordered && Set(recalled.order).isDisjoint(with:first.order) &&
                         s.boardMessageID == s.messageID && m.project == base,
                         "resuming an older list validates fresh IDs and keeps both historical orders")
        let live = s.messageID
        for n in 1...52 {
            s.beginMessage("问 \(n)",context:AgentTurnContext(m))
            s.answer(note,to:s.promptText)
        }
        try verifyStudio(s.history.count == 50 && s.history.first?.id == live &&
                         s.history.compactMap(\.delivery).count == 1 && s.currentMessage.delivery == nil,
                         "long conversations keep the active delivery reachable without copying it into later replies")
        try await s.place(recalled.order,on:m,at:base.duration,owner:live)
        try verifyStudio(s.currentReceipt == nil && s.reply == note && s.boardMessageID == live &&
                         s.history.first?.reply != note && m.project.duration > base.duration,
                         "placing a prior list keeps the subsequent answer and receipt separate")
        let old = AgentDelivery(first)
        try verifyStudio((try? old.restored(on:m)) == nil,"historical source revisions cannot authorize new edits")
        try await s.submit("撤销本轮",on:m)
        try verifyStudio(m.project == base,"older-answer placement can be undone without editing its source media")
    }

    private static func checkWordRangeDelivery(_ url:URL) async throws {
        // The second and third words span a sentence boundary but are a
        // continuous cut from one timeline occurrence.
        let transcript = Transcript(words:[
            .init(start:0.3,end:0.7,text:"素材"),
            .init(start:0.8,end:1.3,text:"保留。"),
            .init(start:1.5,end:2.0,text:"继续"),
            .init(start:2.2,end:2.8,text:"核对。"),
            .init(start:4.0,end:4.5,text:"下一段。")
        ],language:"zh")
        let m = try await interviewFixture(url,transcript:transcript)
        defer { m.stopInterviewPreview(); m.forgetSlot() }
        let e = try m.interviewEvidence(scope:.timeline), base = m.project
        let s = m.interview
        guard let first = e.doc.words.firstIndex(where:{ $0.text.contains("保留") }),
              let last = e.doc.words.firstIndex(where:{ $0.text == "继续" }),
              let later = e.doc.words.firstIndex(where:{ $0.text.contains("下一段") }),
              e.candidates.contains(where:{ $0.words.contains(first) && !$0.words.contains(last) }) else {
            throw MCPToolError("Expected a word range crossing the sentence boundary")
        }
        let reason = "保留解释和紧接的动作"
        let quote = try e.exactQuote(first:e.ids[first],last:e.ids[last],reason:reason)
        let second = try e.exactQuote(first:e.ids[later],last:e.ids[later],reason:"接到下一段")
        let expected = 24..<60
        try s.present([quote,second],in:e,prompt:"选出并标记这两段")
        guard let board = s.board else { throw AgentBoard.stale }
        try verifyStudio(board.rows[0].frames == [expected] && board.rows[0].text == e.doc.text(first..<(last+1)) &&
                         board.rows[0].reason == reason && m.project == base && m.interviewMonitor == nil,
                         "cross-candidate card owns the exact source frames, quote and reason without editing or playing")

        try s.listen(board.order[0],on:m)
        try verifyStudio(s.listening == board.order[0] &&
                         m.interviewMonitor?.project.clips.contains(where:{ $0.kind == .video &&
                            abs($0.sourceStart-0.8) < 0.00001 && abs($0.duration-1.2) < 0.00001 }) == true,
                         "word-range audition starts and ends at the displayed clip boundaries")
        m.stopInterviewPreview()

        let reversed = [second,quote]
        let arrangement = try s.preparedArrangement(.init(at:base.duration,breaths:false),ordered:reversed,list:board,on:m)
        let staged = arrangement.edit.clips.filter { $0.kind == .video }.sorted { $0.start < $1.start }
        try verifyStudio(staged.map { e.time.frame($0.sourceStart,.toNearestOrAwayFromZero) } == [120,24] &&
                         arrangement.prepared.rows.map(\.reason) == reversed.map(\.reason) && m.project == base,
                         "prearrangement preserves exact word ranges and reasons in requested order without writing")
        let saved = try StoredAgentPlacement(source:arrangement.prepared,order:arrangement.prepared.order,
                                              baseline:base,edit:arrangement.edit,partCounts:arrangement.partCounts,prior:nil)
        let decoded = try JSONDecoder().decode(StoredAgentPlacement.self,from:JSONEncoder().encode(saved))
        let savedCandidates = try decoded.rows.map { try board.sources.candidate($0.candidateID,reason:$0.reason) }
        let recovered = try AgentBoard(evidence:e,selected:savedCandidates).retainingFrames(decoded.rows)
        try verifyStudio(recovered.order == arrangement.prepared.order &&
                         recovered.rows.map(\.reason) == reversed.map(\.reason) &&
                         recovered.rows.map(\.frames) == arrangement.prepared.rows.map(\.frames),
                         "the placement record round-trips word-range anchors, reasons and source frames")
        let (breaths,_) = try board.arranged(board.order,breaths:true)
        try verifyStudio(breaths.rows.map(\.candidate) == [quote,second],
                         "word-range cards can use the existing breath compiler without expanding to candidate sentences")

        let owner = s.messageID
        s.beginMessage("只看另一段",context:AgentTurnContext(m))
        try s.present([second],in:e,prompt:s.promptText)
        guard let history = s.delivery(for:owner) else { throw AgentBoard.stale }
        let recalled = try history.restored(on:m)
        try verifyStudio(recalled.rows.map(\.frames) == board.rows.map(\.frames) &&
                         recalled.rows.map(\.reason) == board.rows.map(\.reason) &&
                         Set(recalled.order).isDisjoint(with:board.order),
                         "history restores word ranges and reasons with fresh interaction identifiers")

        for _ in 0..<2 {
            try await s.copyDelivery([board.order[0]],owner:owner,on:m,at:m.project.duration)
        }
        let copies = m.project.clips.filter { $0.kind == .video && $0.start >= base.duration }.sorted { $0.start < $1.start }
        try verifyStudio(copies.count == 2 && copies.allSatisfy {
            e.time.frame($0.sourceStart,.toNearestOrAwayFromZero) == expected.lowerBound &&
                e.time.frame($0.duration,.toNearestOrAwayFromZero) == expected.count
        } && s.delivery(for:owner)?.rows[0].reason == reason,
                         "repeated history placement pulls the same exact source frames twice")
    }

    static func agentListContract() throws {
        let e = try frameFixture((0..<38).map { ($0 * 60, 45, "第\($0 + 1)句完整的原话。") })
        let t = InterviewTurn(evidence:e,prompt:"帮我把直接夸赞豆包工作的内容剪辑出来")
        let exposed = InterviewTools.definitions(external:false,queryOnly:true)
        try verifyStudio(exposed.contains { ($0["name"] as? String) == "present_segments" &&
            ($0["annotations"] as? [String:Any])?["readOnlyHint"] as? Bool == true },
            "Codex has a display-only segment list tool")
        _ = try t.call("get_context",[:])
        _ = try t.call("search_segments",["limit":38])
        try verifyStudio(t.selected.isEmpty && t.visible.count == 38 && !t.produced,
                         "search results are never the visible selection")
        let ids = ["c19","c4","c23"]
        for bad in [[],["c100"],["c2","c2"]] as [[String]] {
            try verifyStudio((try? t.call("present_segments",["candidateIDs":bad])) == nil && t.selected.isEmpty,
                             "empty, unseen or duplicate IDs cannot become picks")
        }
        let result = try t.call("present_segments",["candidateIDs":ids])
        try verifyStudio(t.selected.map(\.id) == ids && result["count"] as? Int == 3 &&
                         !t.produced && t.draft == nil && !t.requestedPreview,
                         "38 matches become 3 ordered selections without autoplay or edits")
        let board = try AgentBoard(evidence:e,selected:t.selected)
        let readThenDraft = InterviewTurn(evidence:e,prompt:"剪成 45 秒的短版")
        _ = try readThenDraft.call("get_context",[:])
        _ = try readThenDraft.call("search_segments",[:])
        _ = try readThenDraft.call("present_segments",["candidateIDs":ids])
        _ = try readThenDraft.call("search_segments",["offset":35])
        let mixed = try? readThenDraft.call("create_cut_draft",["candidateIDs":ids])
        try verifyStudio(mixed == nil && readThenDraft.selected.map(\.id) == ids && !readThenDraft.produced,
                         "later search or draft calls cannot replace a delivered list with an autoplaying draft")
        let followup = InterviewTurn(evidence:e,prompt:"只留下前两句",visible:board.rows.map(\.candidate))
        let context = try followup.call("get_context",[:])
        try verifyStudio((context["visibleCandidates"] as? [[String:Any]])?.compactMap { $0["candidateID"] as? String } == ids,
                         "the next turn addresses the on-screen order")
        let safe = ["就这几个放到最后面","把这些片段全部加入时间线。","全部加入时间线","把这三段加到时间线末尾",
                    "append all to the timeline","Add these clips to the end."]
        let unsafe = ["先别把这些放到最后面","这些片段能全部加入时间线吗？","只把第二段放到最后面",
                      "找几段夸赞豆包的内容剪辑出来","不要全部加入时间线","如果全部加入时间线会怎么样","append all except the second"]
        try verifyStudio(safe.allSatisfy { AgentPlacement.matches($0,count:3) } &&
            unsafe.allSatisfy { !AgentPlacement.matches($0,count:3) } && !AgentPlacement.matches("把这三段加到时间线末尾",count:2),
            "only explicit whole-list placement is authorized")
    }
}

extension SelfTest {
    static let agentPrompt = "帮我把直接夸赞豆包工作的内容剪辑出来"
    static let agentTranscript = Transcript(words:[
        .init(start:0.4,end:2.1,text:"你会怎么评价豆包工作？"),
        .init(start:3,end:6.2,text:"我觉得豆包工作的语音理解特别准确。"),
        .init(start:7,end:9.2,text:"它还可以导入一个表格。"),
        .init(start:10,end:12.3,text:"有人说豆包工作好用，我还没试过。"),
        .init(start:14,end:17.5,text:"我最喜欢豆包工作的总结功能，真的非常出色。"),
        .init(start:19,end:21.8,text:"我不觉得豆包工作的排版有多好。"),
        .init(start:23,end:26.6,text:"豆包工作帮我省下好多时间，我非常满意。"),
        .init(start:28,end:29.4,text:"好，今天就先到这里。")
    ],language:"zh")

    static func checkAgentPicks(_ movie:URL,dir:URL) async throws {
        guard TestRuntime.background else { throw MCPToolError("Background only") }
        let anchor = testingWindow()
        defer { anchor.orderOut(nil) }
        let files = FileManager.default
        try files.createDirectory(at:dir,withIntermediateDirectories:true)
        let scratch = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at:scratch,withIntermediateDirectories:true)
        defer { try? files.removeItem(at:scratch) }
        let url = scratch.appendingPathComponent("访谈原片.mp4")
        try files.copyItem(at:movie,to:url)
        let saved = Transcripts.folder.appendingPathComponent(ReverseAudio.cacheName(for:url)+".json")
        guard !files.fileExists(atPath:saved.path) else { throw MCPToolError("Expected an isolated media cache") }
        defer { Transcripts.shared.forget(url); try? files.removeItem(at:saved) }
        Transcripts.shared.install(agentTranscript,for:url)
        try agentListContract()
        if CommandLine.arguments.contains("--followup68") && CommandLine.arguments.contains("--codex") {
            try await checkFollowUpScope(url,live:true)
            return
        }
        if CommandLine.arguments.contains("--agent-ui") {
            try await checkAgentWindow(url,dir:dir)
            return
        }
        let m = try await interviewFixture(url,transcript:agentTranscript)
        defer { m.stopInterviewPreview(); m.forgetSlot() }
        if !CommandLine.arguments.contains("--codex") {
            try await checkTurnDeliveries(url)
            try await checkWordRangeDelivery(url)
        }
        let original = m.project, s = m.interview, before = m.cutStamp
        defer { s.dialog.close() }
        let e = try m.interviewEvidence(scope:.timeline)
        let ids = ["c2","c5","c7"]
        if CommandLine.arguments.contains("--codex") {
            try await s.submit(agentPrompt,on:m)
            log("AGENT real CLI \(s.lastTools) picks \(s.items.map(\.id)) \(s.proof?.milliseconds ?? 0)ms")
            try verifyStudio(s.lastTools.contains("present_segments") && s.lastTools.first == "get_context" &&
                             Set(s.items.map(\.id)) == Set(ids), "Codex selected only direct praise, excluding reported, negated, factual and question lines")
        } else {
            let turn = InterviewTurn(evidence:e,prompt:agentPrompt)
            _ = try turn.call("get_context",[:])
            _ = try turn.call("search_segments",[:])
            _ = try turn.call("present_segments",["candidateIDs":ids])
            try s.present(turn.selected,in:e)
        }
        let firstConnection = s.dialog.identity
        guard let b = s.board, b.count == 3 else { throw MCPToolError("missing board") }
        try verifyStudio(m.project == original && m.cutStamp == before && m.interviewMonitor == nil && s.draft == nil,
                         "selection alone does not touch media, playback or the edit")
        try verifyStudio(b.rows.allSatisfy { !$0.before.isEmpty && !$0.after.isEmpty }, "adjacent context stays outside the selected quote")
        if CommandLine.arguments.contains("--codex") {
            let parent = s.messageID
            try await s.submit("这几段讲了什么？请用 Markdown 表格回答，时间和内容两列，每段一行，内容里加粗关键词。",on:m)
            try verifyStudio(s.history.last?.id == parent && s.history.last?.delivery?.rows.count == 3 &&
                             s.boardMessageID == parent && s.currentMessage.delivery == nil && s.board?.order == b.order &&
                             s.dialog.identity == firstConnection && m.project == original && m.cutStamp == before,
                             "a live summary follows the original picks without replacing them or editing")
            try await checkLiveSummary(m,dir:dir)
        }
        s.movePick(b.rows[2].id,before:0,on:m)
        let shifted = [b.rows[2],b.rows[0],b.rows[1]]
        try verifyStudio(s.board?.order == shifted.map(\.id) && s.items == shifted.map(\.candidate) && m.project == original,
                         "reorder changes the visible and conversational order together")
        if CommandLine.arguments.contains("--codex") {
            try await s.submit("从这几个里只留下前两个，按现在的顺序给我。",on:m)
            log("AGENT real CLI refine \(s.lastTools) picks \(s.items.map(\.id)) \(s.proof?.milliseconds ?? 0)ms")
            try verifyStudio(s.lastTools.contains("present_segments") && s.items == shifted.prefix(2).map(\.candidate)
                && m.project == original && s.draft == nil, "Codex respects manual order when filtering")
            try verifyStudio(firstConnection != nil && s.dialog.identity == firstConnection &&
                s.dialog.launches == 1 && s.dialog.completed >= 3,
                "selection, summary and filtering use the same live Codex process and thread")
        }
        guard let picked = s.board else { throw MCPToolError("missing refined picks") }
        let n = original.clips.count, prior = original.duration
        try await s.submit("就这几个放到最后面",on:m)
        let added = m.project.clips.dropFirst(n)
        let video = added.filter { $0.kind == .video }.sorted { $0.start < $1.start }
        try verifyStudio(m.book.timelines.count == 1 && m.cutStamp.slot == before.slot && video.count == picked.count &&
            abs(m.project.duration-prior-picked.seconds) < 0.00001 && video.allSatisfy { c in c.linkID != nil &&
                added.contains { $0.kind == .audio && $0.linkID == c.linkID && $0.start == c.start } } &&
            zip(video,picked.rows).allSatisfy { abs($0.sourceStart-$1.candidate.start)<0.00001 },
            "exact follow-up adds the displayed order as linked audio/video on the same timeline")
        let copy = try JSONDecoder().decode(SavedDocument.self,from:Data(contentsOf:m.recoveryURL))
        try verifyStudio(copy.project == m.project && m.undoableCut == s.lastReceipt?.id && s.lastTools.isEmpty,
                         "one durable transaction without another CLI round trip")
        try await s.submit("撤销本轮",on:m)
        try verifyStudio(m.project == original && s.board?.evidence.stamp == m.cutStamp && s.placed == nil,
                         "undo restores the entire timeline and its source picks")
        let marks = m.agentMarkRects(source:nil,width:600,x:{ CGFloat($0) * 10 - 3 })
        try verifyStudio(marks.count == picked.count && marks.allSatisfy { !$0.1 && $0.0.height <= 2 },
                         "timeline only, understated selection ranges follow the viewport")
        s.pointer.hover = picked.rows[0].id
        try verifyStudio(m.agentMarkRects(source:nil,width:600,x:{ CGFloat($0) * 10 - 3 }).filter(\.1).count == 1,
                         "hover emphasizes only one timeline source")
        m.mutate { $0.audioTracks[0].locked = true }
        let locked = m.project
        let denied: Void? = try? await s.place(picked.order,on:m,at:m.project.duration)
        try verifyStudio(denied == nil && m.project == locked && m.agentMarkRects(source:nil,width:600,x:{ CGFloat($0) }).isEmpty,
                         "stale placement fails closed and removes stale marks")
        let source = try await interviewFixture(url,transcript:agentTranscript)
        defer { source.stopInterviewPreview(); source.forgetSlot() }
        let asset = source.project.assets[0].id, session = source.interview
        let media = try source.interviewEvidence(scope:.asset(asset))
        try session.present(try ids.map(media.candidate),in:media)
        guard let list = session.board else { throw AgentBoard.stale }
        try session.locate(list.order[1],on:source)
        try verifyStudio(source.browser.target?.id == asset && abs(source.browser.range.time - 14) < 0.04 &&
            source.agentMarkRects(source:asset,width:600,x:{ CGFloat($0) * 10 }).count == 3 &&
            source.agentMarkRects(source:nil,width:600,x:{ CGFloat($0) * 10 }).isEmpty &&
            source.agentMarkRects(source:UUID(),width:600,x:{ CGFloat($0) * 10 }).isEmpty, "asset badge, jump and marks stay on the source")
        try await session.place([list.order[1]],on:source,at:source.project.duration+2)
        try verifyStudio(session.board?.evidence.stamp == source.cutStamp && source.project.clips.contains {
            $0.kind == .video && abs($0.start-prior-2) < 0.001 && abs($0.sourceStart-14) < 0.001
        }, "one asset selection lands at the exact requested time")
        session.reset()
        try verifyStudio(source.agentMarkRects(source:asset,width:600,x:{ CGFloat($0) * 10 }).isEmpty, "clear conversation removes highlights")
        try await checkDraftPlacement(url)
        try await checkFollowUpScope(url)
    }

    private static func checkFollowUpScope(_ url:URL,live:Bool = false) async throws {
        let m = try await interviewFixture(url,transcript:agentTranscript)
        defer { m.stopInterviewPreview(); m.forgetSlot() }
        let asset = m.project.assets[0].id, s = m.interview
        m.mediaSelection = [asset]
        let e = try m.interviewEvidence(scope:.asset(asset))
        let quote = try e.candidate("c2")
        try s.present([quote],in:e,prompt:"剪一版")
        try s.appendCandidate(quote,on:m)
        guard let draft = s.draft, let list = s.board else { throw AgentBoard.stale }
        m.mediaSelection = []
        let original = m.project
        let implicit = try s.scope(on:m)
        try verifyStudio(implicit == .asset(asset),"clearing the bin selection keeps the source draft in context")
        m.split(clip:original.clips[0].id,at:21)
        m.selection = []
        let edited = m.project
        try verifyStudio(original != edited && (try? m.validateCutStamp(e.stamp)) == nil,"manual timeline split expires old permissions")
        if live {
            defer { s.dialog.close() }
            try await s.submit("只找出夸赞语音理解特别准确的那句话，给我一个片段。",on:m)
            let identity = s.dialog.identity
            try verifyStudio(identity != nil && s.board?.rows.first?.text.contains("语音理解") == true &&
                             s.board?.source == asset && m.project == edited,"Codex continues a source draft after splitting the timeline")
            m.selection = [edited.clips[0].id]
            let captured = AgentTurnContext(m)
            m.selection = []
            try await s.submit("在这段时间线里，只找出夸赞总结功能的那句话，给我一个片段。",on:m,snapshot:captured)
            try verifyStudio(s.dialog.identity == identity && s.dialog.launches == 1 && s.dialog.completed == 2 &&
                             s.board?.rows.first?.text.contains("总结功能") == true && s.board?.source == nil &&
                             s.draft == nil && m.project == edited && m.mediaSelection.isEmpty,
                             "Codex switches to timeline in the same thread without a bin selection or write")
            return
        }
        let fresh = try m.interviewEvidence(scope:s.scope(on:m))
        s.refreshDraftForConversation(fresh,on:m)
        try verifyStudio(s.draft?.id == draft.id && s.draft?.evidence.stamp == m.cutStamp &&
                         s.board?.order == list.order && !s.canApply && m.project == edited,
                         "a follow-up keeps unchanged source cuts without renewing approval")
        let context = AgentTurnContext(m)
        m.selection = [edited.clips[0].id]
        try verifyStudio(try context.selection.get() == .asset(asset),"the submitted scope survives a later click")
        let selected = try s.scope(on:m)
        guard case .range = selected else { throw MCPToolError("Explicit timeline range lost") }
        let next = try m.interviewEvidence(scope:selected)
        let independent = s.conversationBase(in:next)
        try verifyStudio(independent == nil && s.draft != nil && m.project == edited,
                         "new timeline selection can start a clean turn without deleting the old answer")
        s.beginMessage("从时间线找一句",context:AgentTurnContext(m))
        try s.present([next.candidate("c1")],in:next)
        try verifyStudio(s.history.last?.delivery?.isDraft == true && s.draft == nil && s.board?.evidence.scope == selected &&
                         !s.canApply && m.project == edited,"new picks archive the old draft and never authorize a stale edit")
    }

    private static func checkDraftPlacement(_ movie:URL) async throws {
        let m = try await interviewFixture(movie,transcript:agentTranscript)
        defer { m.stopInterviewPreview();m.forgetSlot() }
        let e = try m.interviewEvidence(scope:.timeline), s = m.interview, original = m.project
        let quotes = try ["c2","c5"].map(e.candidate)
        try s.present(quotes,in:e)
        for c in quotes { try s.appendCandidate(c,on:m) }
        guard let list = s.board else { throw AgentBoard.stale }
        s.pointer.expanded = true
        s.movePick(list.order[1],before:0,on:m)
        guard let picks = s.board, let plan = s.draft?.plan else { throw AgentBoard.stale }
        try verifyStudio(picks.order == Array(list.order.reversed()) && s.pointer.expanded &&
                         picks.rows.map(\.frames) == plan.segments.map(\.intervals),
                         "draft reorder keeps the cards open and uses the actual compiled cuts")
        let first = picks.rows[0]
        try await s.place([first.id],on:m,at:m.project.duration)
        let newFrames = e.time.frame(m.project.duration-original.duration,.toNearestOrAwayFromZero)
        try verifyStudio(newFrames == first.frameCount && s.board?.evidence.stamp == m.cutStamp &&
                         s.board?.order == picks.order && s.draft?.plan.segments.map(\.intervals) == picks.rows.map(\.frames) &&
                         !s.canApply,"inserting a draft row retains exact frames and other actionable rows")
        try s.locate(picks.order[1],on:m)
        try await s.submit("撤销本轮",on:m)
        try verifyStudio(m.project == original && s.board?.evidence.stamp == m.cutStamp && s.board?.order == picks.order,
                         "draft row undo restores the original with the same selections")
    }
}
