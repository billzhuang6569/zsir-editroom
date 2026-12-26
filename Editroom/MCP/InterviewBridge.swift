import Foundation

/// Exhaustive policy shared by the catalogue and request dispatch. An unclassified
/// tool cannot accidentally reach the live document.
enum CutRoute {
    case read, viewer, draft, commit, interview, history, library, job, save, automatic, captionJob
    static let edits: Set<String> = [
        "apply_highlighted_transcript","create_multicam_group","place_multicam_group","add_clip","add_title",
        "move_clip","trim_clip","set_speed","set_speed_ramp","set_captions","set_caption_splits","split_clip",
        "delete_clips","remove_range","set_grade","set_audio","set_transition","add_track","set_sequence",
        "set_marker","delete_markers","set_in_out","set_effects","set_transform","set_title_style","freeze_frame",
        "reverse_clip","detach_audio","duplicate_clip","set_track","add_solid","set_solid_color",
        "format_content","apply_content_edit"
    ]
    @MainActor static func resolve(_ name: String) -> Self? {
        if edits.contains(name) { return .commit }
        if InterviewTools.special.contains(name) { return .interview }
        switch name {
        case "recognize_captions","translate_captions","resolve_caption_change": return .captionJob
        case "cancel_caption_job": return .viewer
        case "get_captions","get_caption_changes","caption_status","get_project","list_media","analyze_media","get_transcript","look_at_media","get_media_frames",
             "plan_highlighted_transcript","plan_multicam_sync","plan_subtitle_overlay","find_person_media",
             "plan_breath_cuts","plan_handoff","verify_handoff","get_frame","list_looks","export_status",
             "search_media","get_content","search_content","get_content_selection","get_content_usage": return .read
        case "select_content","reveal_content","playback": return .viewer
        case "plan_content_edit": return .draft
        case "history": return .history
        case "import_media","download_media": return .library
        case "note_media","export","export_handoff","render_subtitle_overlay","transcribe_doubao",
             "transcribe_local_doubao","submit_doubao","poll_doubao": return .job
        case "save_project": return .save
        case "auto_edit": return .automatic
        default: return nil
        }
    }

    static func editSchema(_ original: [String:Any]) -> [String:Any] {
        var result = original
        guard let name = result["name"] as? String,
              edits.contains(name) || ["recognize_captions","translate_captions","resolve_caption_change","history","auto_edit","import_media","download_media"].contains(name),
              var schema = result["inputSchema"] as? [String:Any],
              var props = schema["properties"] as? [String:Any] else { return result }
        for key in ["operationID","expectedProjectID","expectedTimelineSlot"] {
            props[key] = ["type":"string","description":"For safe retries, pin to get_context and reuse the same operationID."]
        }
        props["expectedRevision"] = ["type":"integer","minimum":0]
        props["expectedPoolRevision"] = ["type":"integer","minimum":0]
        schema["properties"] = props
        result["inputSchema"] = schema
        return result
    }
}

@MainActor
final class InterviewBridge {
    // External clients never share the built-in assistant's proposed cut or confirmation.
    private final class ClientTurn {
        let reads:AgentDiscoveryReads
        let initialResultSetID:String?
        var draftTurn:InterviewTurn?
        var deliveredTurn:InterviewTurn?
        var delivery:AgentDelivery?

        init(_ reads:AgentDiscoveryReads,initialResultSetID:String?,delivery:AgentDelivery?) {
            self.reads = reads
            self.initialResultSetID = initialResultSetID
            self.delivery = delivery
        }
    }

    private var turns: [String:ClientTurn] = [:]
    private var order: [String] = []
    private var reviewing: (client:String, version:String, id:String)?
    private var jobs: [[String:Any]] = []
    func clear() { turns.removeAll(); order = []; reviewing = nil; jobs = [] }

    /// Side effects have a session activity record. They are not undoable edits.
    func job(_ id: String, name: String, scope: CutStamp, by: String, status: String) {
        jobs.removeAll { $0["id"] as? String == id }
        jobs.insert(["id":id,"tool":name,"timelineSlot":scope.slot,"projectID":scope.projectID,
            "revision":scope.revision,"author":by,"status":status,"undoable":false],at:0)
        if jobs.count > 40 { jobs.removeLast() }
    }

    static func request(_ name: String, _ a: [String:Any], by author: String) throws -> CutRequest {
        let key = a["operationID"] as? String ?? UUID().uuidString
        if a["operationID"] != nil && !(a["operationID"] is String) { throw MCPToolError("operationID 格式无效。") }
        return CutRequest(author:author,tool:name,operation:key,
                          fingerprint:CutHash.text(try CutHash.json(a.filter { $0.key != "operationID" })))
    }

    static func expected(_ a: [String:Any], _ stamp: CutStamp, required: Bool = false) throws {
        if required {
            guard a["operationID"] is String, a["expectedProjectID"] is String, a["expectedTimelineSlot"] is String
            else { throw MCPToolError("需明确指定项目、时间线及 operationID。") }
        }
        if (a["expectedProjectID"] != nil && a["expectedProjectID"] as? String != stamp.projectID) ||
            (a["expectedTimelineSlot"] != nil && a["expectedTimelineSlot"] as? String != stamp.slot) {
            throw MCPToolError("scope_mismatch：请核对项目和时间线。")
        }
        if (a["expectedRevision"] != nil && a["expectedRevision"] as? Int != stamp.revision) ||
            (a["expectedPoolRevision"] != nil && a["expectedPoolRevision"] as? Int != stamp.poolRevision) {
            throw MCPToolError("stale：时间线当前修订 \(stamp.revision)，素材池修订 \(stamp.poolRevision)。请刷新 get_context。")
        }
    }

    static func json(_ object: [String:Any]) throws -> [[String:Any]] {
        [["type":"text","text":try CutHash.json(object)]]
    }

    static func report(_ r: CutReceipt, on m: EditorModel, replay: Bool = false) -> [String:Any] {
        var data = r.json
        data["status"] = "ok"; data["error"] = NSNull()
        data["projectID"] = m.edits.projectID
        data["poolRevision"] = m.edits.poolRevision
        data["replayed"] = replay
        data["undone"] = m.edits.rounds[r.id]?.undone ?? false
        return data
    }

    private func store(_ turn: ClientTurn, for author: String) {
        order.removeAll { $0 == author }
        order.append(author)
        if order.count > 8 { turns[order.removeFirst()] = nil }
        turns[author] = turn
    }

    func complete(_ key: String, range: Range<Double>) {
        guard let review = reviewing, key == review.id, let turn = turns[review.client]?.draftTurn,
              review.version == turn.draft?.key else { return }
        turn.recordPlayback(range)
    }

    /// The same wire names also have long-standing direct library/transcript APIs.
    static func usesDiscovery(_ name:String,_ args:[String:Any]) -> Bool {
        switch name {
        case "list_media": return args["event_id"] == nil && ["query","offset","limit"].contains { args[$0] != nil }
        case "get_content","search_content":
            return ["candidateID","resultSetID","scope","sourceIDs","assetOffset"].contains { args[$0] != nil }
        default: return false
        }
    }

    private func readArguments(_ args:[String:Any],selection:Result<InterviewScope,Error>) throws -> [String:Any] {
        var input = args
        guard input["source"] == nil,input["usage"] == nil else { throw MCPToolError("conflicting_read_scope") }
        if input["scope"] as? String == "range" {
            switch try? selection.get() {
            case .range,.words,.excerpts: input["scope"] = "current"
            default: throw MCPToolError("scope_mismatch：当前没有可用的范围。")
            }
        }
        if input["scope"] as? String == "assets",input["sourceIDs"] == nil,
           case .asset = try? selection.get() { input["scope"] = "current" }
        return input
    }

    private func discovery(on m:EditorModel,context:AgentTurnContext,by author:String) -> AgentDiscovery {
        let active = m.interview.presentingClient == author ? m.interview.activeDelivery : turns[author]?.delivery
        return AgentDiscovery(on:m,context:context,messages:[],active:active)
    }

    func call(_ name: String, _ a: [String:Any], on m: EditorModel, by author: String,
              connected: () -> Bool) async throws -> [String:Any] {
        guard connected() else { throw MCPToolError("连接已关闭。") }
        let stamp = m.cutStamp
        let request = try Self.request(name,a,by:author)
        if name == "apply_cut_draft" || name == "undo_round" {
            if let replay = try m.edits.replay(request) { return Self.report(replay,on:m,replay:true) }
            try Self.expected(a,stamp,required:true)
            if name == "undo_round" {
                guard let id = a["roundID"] as? String else { throw MCPToolError("请明确要撤销的 roundID。") }
                let r = try await m.reverseCut(round:id,redo:false,request:request,connected:connected)
                return Self.report(r,on:m)
            }
        }
        if name == "get_context" {
            let context = AgentTurnContext(m)
            let selected = context.nativeSelection
            let evidence = (try? selected.get()).flatMap { try? m.interviewEvidence(scope:$0) }
            let previous = turns[author]
            let prior = previous?.reads.discovery.context
            let discovery = discovery(on:m,context:context,by:author)
            let client:ClientTurn
            if let previous, let prior, prior.stamp == stamp, prior.selectedSourceIDs == context.selectedSourceIDs,
               (try? prior.nativeSelection.get()) == (try? selected.get()),previous.initialResultSetID == evidence?.resultSet {
                client = previous
            } else {
                let turn = evidence.map { InterviewTurn(evidence:$0,prompt:"剪一版",external:true) }
                client = ClientTurn(AgentDiscoveryReads(discovery:discovery,initial:turn,external:true),
                                    initialResultSetID:evidence?.resultSet,delivery:previous?.delivery)
            }
            if m.interview.presentingClient == author, let list = m.interview.board, let shown = client.deliveredTurn {
                shown.reflectDisplay(list.rows.map(\.candidate))
            }
            let read = try client.reads.call(name,readArguments(a,selection:selected),on:m,discovery:discovery)
            store(client,for:author)
            var out: [String:Any] = [
                "status":"ok","error":NSNull(),"warnings":[String](),"projectID":stamp.projectID,"timelineSlot":stamp.slot,
                "revision":stamp.revision,"timelineRevision":stamp.revision,"poolRevision":stamp.poolRevision,
                "sequence":m.edits.sequence,"playheadMs":Int((m.playhead*1000).rounded()),"selection":m.selection.map(\.uuidString),
                "clipLocks":(m.edits.locks[stamp.slot] ?? []).map(\.uuidString),"subtitleLock":m.edits.subtitleLocks.contains(stamp.slot),
                "sessionJobs":jobs.filter { $0["projectID"] as? String == stamp.projectID },
                "recent":m.edits.recent.prefix(10).map { Self.report($0,on:m) }
            ]
            if let operation = a["operationID"] as? String {
                let id = CutRequest(author:author,tool:"",operation:operation,fingerprint:"").key
                if let hit = m.edits.results[id] { out["receipt"] = Self.report(hit,on:m,replay:true) }
            }
            out.merge(read) { _,new in new }
            out.merge(context.context) { _,new in new }
            if let reason = read["transcriptUnavailable"] as? String {
                out["warnings"] = [reason]
                if client.reads.scope == .current { out["scope"] = "no_transcript" }
            }
            if var overview = out["discovery"] as? [String:Any] {
                overview["previousSearches"] = client.reads.searches.map(\.data)
                out["discovery"] = overview
            }
            if let turn = client.draftTurn, let draft = turn.draft { out["draft"] = turn.summary(draft) }
            return out
        }
        guard let client = turns[author] else { throw MCPToolError("请先 get_context。") }
        let context = client.reads.discovery.context
        try m.validateCutStamp(context.stamp)
        if AgentDiscoveryReads.tools.contains(name) {
            let metadata = discovery(on:m,context:context,by:author)
            return try client.reads.call(name,readArguments(a,selection:context.nativeSelection),on:m,discovery:metadata)
        }
        if name == "present_segments" {
            guard let resultSetID = a["resultSetID"] as? String, let turn = client.reads.turn(forResultSetID:resultSetID) else {
                throw AgentBoard.stale
            }
            var out = try m.interview.presentFromClient(author,turn:turn,args:a,on:m)
            client.deliveredTurn = turn
            client.delivery = m.interview.activeDelivery
            out["listID"] = client.delivery?.listID.uuidString
            return out
        }
        if name == "create_cut_draft" {
            guard a["targetTimelineSlot"] as? String == stamp.slot, a["baseRevision"] as? Int == stamp.revision,
                  let resultSetID = a["resultSetID"] as? String, let turn = client.reads.turn(forResultSetID:resultSetID) else {
                throw MCPToolError("stale：请重新检索并绑定当前目标。")
            }
            _ = try InterviewSkill.load()
            try turn.sources.validate(on:m)
            let out = try turn.call(name,a)
            client.draftTurn = turn
            return out
        }
        guard let t = client.draftTurn else { throw MCPToolError("请先生成草稿。") }
        try t.sources.validate(on:m)
        do {
            guard let d = t.draft, a["draftID"] as? String == d.id, a["draftVersion"] as? Int == d.version,
                  a["digest"] as? String == d.plan.digest else {
                throw MCPToolError("stale：草稿已更新。当前版本 \(t.draft?.version ?? 0)，请刷新 get_context。")
            }
            switch name {
            case "apply_cut_draft":
                let proof = try InterviewSkill.load()
                let receipt = try await m.applyShortCut(d,request:request,proof:.init(version:proof.version,digest:proof.digest,
                    backend:author,model:nil,tools:[name],milliseconds:0,references:[]),connected:connected)
                return Self.report(receipt,on:m)
            case "reject_cut_draft":
                if reviewing?.client == author && reviewing?.version == d.key { m.stopInterviewPreview(); reviewing = nil }
                turns[author] = nil
                return ["status":"rejected","revision":stamp.revision,"warnings":[String](),"error":NSNull()]
            case "revise_cut_draft":
                guard a["parentVersion"] as? Int == d.version else { throw MCPToolError("stale：请从版本 \(d.version) 继续。") }
                _ = try InterviewSkill.load()
            case "preview_cut_draft":
                try m.validateCut(d)
                var out = try t.call(name,a)
                var range = 0.0..<d.duration
                if let id = t.previewSegment, let s = d.plan.segments.first(where:{ $0.id == id }) {
                    range = d.evidence.time.seconds(s.recordIn)..<d.evidence.time.seconds(s.recordIn+s.frames)
                }
                let id = UUID().uuidString
                try m.auditionCut(d.plan.project,range:range,label:"外部草稿 · 第 \(d.version) 版",id:id)
                reviewing = (author,d.key,id)
                out["previewID"] = id; out["playback"] = "starting"
                return out
            default: break
            }
        }
        return try t.call(name,a)
    }
}

extension MCPTools {
    static func call(_ name: String, _ args: [String:Any], model: EditorModel, client: MCPServer.Client?,
                     draft: MCPDraft? = nil, connected: @escaping () -> Bool = { true }) async throws -> [[String:Any]] {
        guard let route = CutRoute.resolve(name) else { throw MCPToolError("未注册的工具 \(name)。") }
        guard connected() else { throw MCPToolError("连接已关闭。") }
        if model.cutRecoveryPending && route != .read && name != "get_context" {
            throw MCPToolError("pending_recovery：请先重新读取工程。")
        }
        if let draft {
            guard route != .interview, route != .captionJob,name != "cancel_caption_job" else { throw MCPToolError("请在采访剪辑中使用采访工具。") }
            if let bound = draft.boundStamp { try model.validateCutStamp(bound) }
            return try await dispatchTool(name,args,model:model,client:client,draft:draft,connected:connected)
        }
        let caller = client?.registration ?? client?.id ?? "Tan Cut：探咔"
        let stamp = model.cutStamp
        switch route {
        case .interview:
            let result = try await model.externalInterviews.call(name,args,on:model,by:caller,connected:connected)
            return try InterviewBridge.json(result)
        case .read where InterviewBridge.usesDiscovery(name,args):
            let result = try await model.externalInterviews.call(name,args,on:model,by:caller,connected:connected)
            return try InterviewBridge.json(result)
        case .job:
            try InterviewBridge.expected(args,stamp)
            try model.validateCutStamp(stamp)
            let id = UUID().uuidString
            func record(_ status: String) {
                model.externalInterviews.job(id,name:name,scope:stamp,by:caller,status:status)
            }
            record("running")
            do {
                let output = try await dispatchTool(name,args,model:model,client:client,connected:connected)
                record(["export","submit_doubao","poll_doubao"].contains(name) ? "dispatched" : "returned")
                return output
            } catch {
                record("failed")
                throw error
            }
        case .read,.draft,.viewer,.save:
            try InterviewBridge.expected(args,stamp)
            if name == "cancel_caption_job" {
                guard let pending = model.captionOperation,pending.0.author == caller,pending.1 == stamp.slot,
                      pending.0.operation == args["operationID"] as? String else { throw MCPToolError("no_matching_job") }
                pending.2.cancel()
                return try InterviewBridge.json(["status":"cancel_requested"])
            }
            return try await dispatchTool(name,args,model:model,client:client,connected:connected)
        default: break
        }
        let request = try InterviewBridge.request(name,args,by:caller)
        if let hit = try model.edits.replay(request) {
            return try InterviewBridge.json(InterviewBridge.report(hit,on:model,replay:true))
        }
        try InterviewBridge.expected(args,stamp)
        guard !MagicShow.isRunning, !MagicState.shared.busy else { throw MCPToolError("busy：当前剪辑展示尚未结束。") }
        var output = [[String:Any]]()
        var applied = [MagicEdit]()
        let result: CutReceipt
        switch route {
        case .captionJob:
            if name == "resolve_caption_change" {
                let source = try reviewSource(args,project:model.project)
                guard let id = args["change_id"] as? String,
                      let item = model.captionReviews(source:source).first(where:{ $0.id == id }),
                      let action = args["action"] as? String,["accept","ignore"].contains(action) else {
                    throw MCPToolError("invalid_or_expired_caption_change")
                }
                let (p,count) = try model.preparedReview(item,accept:action == "accept",all:args["all"] as? Bool == true)
                guard count > 0 else { throw MCPToolError("no_applicable_caption_change") }
                result = try await model.commitAgentEdit(p,stamp:stamp,request:request,connected:connected)
                output = try InterviewBridge.json(["action":action,"count":count,"batch":item.batch])
                break
            }
            result = try await studioJob(name,args,model:model,request:request,connected:connected)
            let current = model.project.captionTracks.map { t in
                ["id":t.id.uuidString,"name":t.name,"count":model.blocks(on:t.id).count,"hidden":t.hidden] as [String:Any]
            }
            var payload:[String:Any] = ["tracks":current,"message":name == "translate_captions" ? model.translation.message : model.captionRecognitionMessage]
            if name == "recognize_captions",let r = model.lastRecognitionResult {
                payload["recognition"] = ["batch":r.batch.uuidString,"filled":r.filled,"pending":r.pending,
                    "skipped":r.skipped,"ranges":r.ranges.map { [$0.lowerBound,$0.upperBound] }] as [String:Any]
            }
            output = try InterviewBridge.json(payload)
        case .history:
            guard let action = args["action"] as? String, ["undo","redo"].contains(action) else {
                throw MCPToolError("action is undo or redo.")
            }
            let redo = action == "redo"
            if let id = redo ? model.redoableCut : model.undoableCut {
                result = try await model.reverseCut(round:id,redo:redo,request:request,connected:connected)
            } else {
                result = try await model.commitPriorHistory(redo:redo,stamp:stamp,request:request,connected:connected)
            }
        case .library:
            let staged = model.agentStaging()
            output = try await dispatchTool(name,args,model:staged,client:client,connected:connected)
            result = try await model.commitImportedPool(staged,stamp:stamp,request:request,connected:connected)
        case .automatic:
            let p = try await MagicShow.automaticProjection(model)
            result = try await model.commitAgentEdit(p,stamp:stamp,request:request,connected:connected)
            model.zoomToFit()
            output = try await dispatchTool("get_project",[:],model:model,client:client)
        case .commit:
            if let raw = args["clip_id"] as? String, let one = UUID(uuidString:raw), let clip = model.project.clip(one) {
                let linked = ["move_clip","trim_clip","split_clip","delete_clips"].contains(name)
                let targets = linked ? model.project.linked([one]) : Set([clip.id])
                if !targets.isDisjoint(with:model.edits.locks[stamp.slot] ?? []) ||
                    model.project.clips.contains(where:{ targets.contains($0.id) && model.project.isLocked($0.trackID) }) {
                    throw MCPToolError("locked_object：所选片段或配对音画已锁定。")
                }
            }
            let marked:SourcePlacement?
            if name == "add_clip", args["use_marked_range"] as? Bool == true {
                marked = try model.explicitSource()
            } else if name == "apply_content_edit", let plan = model.contentSession.markedPlan,
                      plan.id == args["plan_id"] as? String {
                marked = plan.source
            } else { marked = nil }
            let staged = MCPDraft(project:model.project)
            staged.isTransaction = true; staged.playhead = model.playhead
            output = try await dispatchTool(name,args,model:model,client:client,draft:staged)
            applied = staged.edits
            result = try await model.commitAgentEdit(staged.project,stamp:stamp,request:request,connected:{
                guard connected() else { return false }
                guard let marked else { return true }
                return (try? model.explicitSource()) == marked
            })
            if name == "apply_content_edit",model.contentSession.markedPlan?.id == args["plan_id"] as? String { model.contentSession.markedPlan = nil }
            if name == "apply_content_edit", model.contentSession.plan?.id == args["plan_id"] as? String {
                model.contentSession.plan = nil
            }
        default: throw MCPToolError("不可用的写入入口。")
        }
        if !applied.isEmpty && model.book.current.slot == result.slot && !model.isBackground {
            reveal(applied,model)
        }
        // Keep the first legacy response intact for callers expecting an array / plain string.
        return try output + InterviewBridge.json(InterviewBridge.report(result,on:model))
    }
}
