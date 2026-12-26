import Foundation
import AppKit

extension SelfTest {
    static func checkBridge(_ movie: URL) async throws {
        func check(_ pass: Bool,_ name: String) throws {
            guard pass else { throw MCPToolError(name) }
            log("46A PASS " + name)
        }
        let defs = MCPTools.definitions
        let names = defs.compactMap { $0["name"] as? String }
        try check(Set(names).count == defs.count && names.allSatisfy { CutRoute.resolve($0) != nil },
                  "D11 catalog \(defs.count) tools classified")
        try check(MCPServer.validLocalHeaders(["host":"127.0.0.1:47921"]) &&
                    !MCPServer.validLocalHeaders(["host":"remote.invalid"]) &&
                    !MCPServer.validLocalHeaders(["host":"localhost","origin":"https://remote.invalid"]),
                  "D11 loopback and origin")
        try check(!InterviewTools.definitions(external:false).contains { $0["name"] as? String == "apply_cut_draft" } &&
                  !InterviewTools.definitions(external:false,queryOnly:true).contains { $0["name"] as? String == "create_cut_draft" },
                  "S1 no write path from an internal CLI")
        let discoveryTools = ["get_context","list_media","read_list","search_segments","search_content","get_content","present_segments"]
        let builtInNames = InterviewTools.definitions(external:false).compactMap { $0["name"] as? String }
        try check(discoveryTools.allSatisfy { names.contains($0) && builtInNames.contains($0) },
                  "shared discovery and selection tools in both catalogues")
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:temp) }
        try check((try? InterviewSkill.load(root:temp)) == nil,"S1 missing skill rejected")
        let skill = try InterviewSkill.load()
        for (file,body) in skill.contents { try (body+" ").write(to:temp.appendingPathComponent(file),atomically:true,encoding:.utf8) }
        try check((try? InterviewSkill.load(root:temp)) == nil,"S1 mismatched skill rejected")
        let resources = InterviewResources.answer("resources/list",params:[:],tools:defs)?["resources"] as? [[String:String]]
        let prompt = InterviewResources.answer("prompts/get",params:["name":"tancut-edit-master"],tools:defs)
        try check(resources?.count == InterviewSkill.files.count && prompt != nil,"S1 external prompt and resources")
        func canMove(_ args: [String] = [], bundle: String = TanCut.bundleID + ".dev",
                     _ settings: Bool = true,_ enabled: Bool = true,_ port: UInt16? = MCPServer.port) -> Bool {
            AgentConnect.canFollowMove(arguments:args,bundle:bundle,enabled:enabled,listeningPort:port,fromSettings:settings)
        }
        try check(!canMove(["--open","test.room"]) && !canMove(["--selftest"]) && !canMove(["--mcp"])
                  && !canMove([],false) && !canMove([],true,false) && !canMove([],true,true,nil)
                  && !canMove([],bundle:"com.billzhuang.tancut.dev.nativeQA")
                  && canMove() && canMove([],bundle:TanCut.bundleID,false),
                  "E4 panel and test launches preserve the external launcher")
        let entry = AgentRegistration(home:temp)
        try check(TanCut.supportDirectory(home:temp).lastPathComponent == "tancut",
                  "fresh installations use the new application support folder")
        let priorFolder = temp.appendingPathComponent("Library/Application Support/" + TanCut.legacyServer,isDirectory:true)
        try FileManager.default.createDirectory(at:priorFolder,withIntermediateDirectories:true)
        try check(TanCut.supportDirectory(home:temp) == priorFolder && entry.folder.path.hasPrefix(priorFolder.path + "/"),
                  "upgrades keep recovery files and credentials at their original path")
        try entry.issue("codex")
        let auth = "Bearer " + (try String(contentsOf:entry.file("codex"),encoding:.utf8))
        try check(entry.identify(source:"codex",header:auth) != nil &&
                  entry.identify(source:"claude-app",header:auth) == nil && entry.identify(source:"codex",header:nil) == nil,
                  "D11 registered client bound to connection")
        try entry.revoke("codex")
        try check(entry.identify(source:"codex",header:auth) == nil, "D11 revocation")
        let m = try await interviewFixture(movie)
        defer { m.forgetSlot() }
        let original = m.project
        let stamp = m.cutStamp
        let one = MCPServer.Client(id:"one",name:"One",lastSeen:Date())
        let two = MCPServer.Client(id:"two",name:"Two",lastSeen:Date())
        func run(_ name: String,_ args: [String:Any],_ client: MCPServer.Client) async throws -> [String:Any] {
            let output = try await MCPTools.call(name,args,model:m,client:client)
            let text = output.last?["text"] as? String ?? ""
            guard let data = try JSONSerialization.jsonObject(with:Data(text.utf8)) as? [String:Any] else {
                throw MCPToolError("工具没有返回可回读的结果")
            }
            return data
        }
        let snapshot = AgentDiscovery(on:m,context:AgentTurnContext(m),messages:[],active:nil).summary(on:m)
        try check(JSONSerialization.isValidJSONObject(snapshot) &&
                  (snapshot["availableSources"] as? [[String:Any]])?.count == 1 &&
                  (try? CutHash.json(["invalid":Date()])) == nil, "D11 encodable project inventory, invalid payload rejected")
        let before = try await run("get_context",[:],one)
        try check(before["projectID"] as? String == stamp.projectID && before["timelineSlot"] as? String == stamp.slot,"D11 bound context")
        let search = try await run("search_segments",["query":"降价"],one)
        _ = try await run("search_segments",["query":""],one)
        let ids = ["c1","c2"]
        let display:[String:Any] = ["candidateIDs":["c2","c1"],"resultSetID":search["resultSetID"]!]
        let unbound = try? await run("present_segments",["candidateIDs":ids,"resultSetID":"expired"],one)
        let foreign = try? await run("present_segments",display,two)
        try check(unbound == nil && foreign == nil && m.interview.board == nil, "MCP display requires this client's current search")
        let displayed = try await run("present_segments",display,one)
        guard let list = m.interview.board else { throw MCPToolError("MCP display missing") }
        try check(displayed["timelineChanged"] as? Bool == false && list.rows.map(\.candidate.id) == ["c2","c1"] &&
                  m.project == original && m.cutStamp == stamp && m.interviewMonitor == nil && m.agentPanelOpen,
                  "MCP shows reviewed clips in supplied order without playing or editing")
        m.interview.movePick(list.order[1],before:0,on:m)
        let ordered = try await run("get_context",[:],one)
        let visible = ordered["visibleCandidates"] as? [[String:Any]]
        try check(visible?.compactMap { $0["candidateID"] as? String } == ids,"MCP follows the editor's reordered list")
        let create: [String:Any] = ["candidateIDs":ids,"targetTimelineSlot":stamp.slot,
                                    "resultSetID":search["resultSetID"]!,"baseRevision":stamp.revision]
        let cross = try? await run("create_cut_draft",create,two)
        try check(cross == nil && m.project == original,"D11 isolated proposals")
        let d = try await run("create_cut_draft",create,one)
        func bind(_ data: [String:Any]) -> [String:Any] { data.filter { ["draftID","draftVersion","digest"].contains($0.key) } }
        _ = try await run("get_context",[:],two)
        _ = try await run("search_segments",["query":""],two)
        let conflict = try? await run("present_segments",display,two)
        try check(conflict == nil && m.interview.items.map(\.id) == ids && m.project == original,
                  "a second client cannot replace the displayed picks")
        m.interview.reset()
        let secondaryDraft = try await run("create_cut_draft",create,two)
        var remove = bind(secondaryDraft)
        remove["parentVersion"] = 1; remove["segmentID"] = "s2"; remove["remove"] = true
        var ambiguous = remove; ambiguous["candidateID"] = "c1"
        let badRemoval = try? await run("revise_cut_draft",ambiguous,two)
        let shorter = try await run("revise_cut_draft",remove,two)
        let staleRemoval = try? await run("revise_cut_draft",remove,two)
        try check(badRemoval == nil && staleRemoval == nil &&
                  (shorter["segments"] as? [[String:Any]])?.count == 1 && m.project == original,
                  "S5 external remove exactly one segment with version guard")
        var revise = bind(d)
        revise["parentVersion"] = 1; revise["segmentID"] = "s2"; revise["candidateID"] = "c4"
        let changed = try await run("revise_cut_draft",revise,one)
        let stale = try? await run("revise_cut_draft",revise,one)
        let report = try await run("review_cut_draft",bind(changed),one)
        try check(stale == nil && report["draftVersion"] as? Int == 2 && m.project == original,"D6 stale revision blocks patch")
        var apply = bind(changed)
        apply["expectedTimelineSlot"] = stamp.slot; apply["expectedProjectID"] = stamp.projectID
        apply["operationID"] = "new"
        let r = try await run("apply_cut_draft",apply,one)
        let repeatReceipt = try await run("apply_cut_draft",apply,one)
        try check(m.book.timelines.count == 2 && m.book.current.slot != stamp.slot &&
                  r["roundID"] as? String == repeatReceipt["roundID"] as? String,
                  "D4 external direct apply once without internal confirmation")
        var undo: [String:Any] = ["operationID":"undo","roundID":r["roundID"]!,"expectedProjectID":stamp.projectID,
                                  "expectedTimelineSlot":m.book.current.slot]
        _ = try await run("undo_round",undo,one)
        let replayedUndo = try await run("undo_round",undo,one)
        let replayed = try await run("apply_cut_draft",apply,one)
        try check(replayedUndo["replayed"] as? Bool == true && replayed["undone"] as? Bool == true && m.project == original,
                  "D7 duplicate undo and apply after undo")
        var trim: [String:Any] = ["clip_id":original.clips[0].id.uuidString,"end":8.0,"operationID":"trim-a",
                                  "expectedProjectID":"wrong","expectedTimelineSlot":stamp.slot]
        let wrong = try? await run("trim_clip",trim,one)
        trim["expectedProjectID"] = stamp.projectID; trim["expectedTimelineSlot"] = "other"
        let wrongTab = try? await run("trim_clip",trim,one)
        try check(wrong == nil && wrongTab == nil && m.project == original,"D11 wrong project and slot")
        trim["expectedTimelineSlot"] = stamp.slot
        m.selection = [original.clips[0].id]
        m.toggleAgentLock()
        let lock = try? await run("trim_clip",trim,two)
        m.toggleAgentLock()
        m.toggleAgentLock(subtitles:true)
        let titles = try? await run("trim_clip",trim,two)
        m.toggleAgentLock(subtitles:true)
        try check(lock == nil && titles == nil && m.project == original,"D16 clip and subtitle locks")
        trim["expectedRevision"] = m.cutStamp.revision
        var calls = 0
        let revoked = try? await MCPTools.call("trim_clip",trim,model:m,client:one) { calls += 1; return calls < 3 }
        try check(revoked == nil && calls >= 3 && m.project == original,"E4 disconnect at commit cancels write")
        let t1 = trim
        var t2 = trim
        t2["end"] = 7.0; t2["operationID"] = "trim-b"
        let left = Task { @MainActor in try? await run("trim_clip",t1,one) }
        let right = Task { @MainActor in try? await run("trim_clip",t2,two) }
        let first = await left.value, second = await right.value
        try check((first == nil) != (second == nil) && m.project.clips.count == 2 &&
                  m.project.clips.allSatisfy { $0.duration == (first == nil ? 7 : 8) },
                  "D11 real concurrent trim stale writer rejected")
        let correct = first == nil ? two : one
        let operation = first == nil ? t2 : t1
        let hit = try await run("trim_clip",operation,correct)
        try check(hit["replayed"] as? Bool == true,"D4 retry live trim returns receipt")
        let edit = m.project
        _ = try await run("history",["action":"undo"],correct)
        try check(m.project == original,"D19 legacy history undo reuses round")
        _ = try await run("history",["action":"redo"],correct)
        try check(m.project == edit,"D19 legacy history redo reuses round")
        undo["operationID"] = "repeat-conflict"
        let attempt = try? await run("undo_round",undo,correct)
        try check(attempt == nil || m.project == edit,"D8 no cross-round removal")
        var ledger = m.edits
        let request = try InterviewBridge.request("trim_clip",operation,by:correct.id)
        let answer = try ledger.replay(request)
        for i in 0...205 {
            ledger.sequence += 1
            let q = CutRequest(author:"two",tool:"trim_clip",operation:"later\(i)",fingerprint:"new")
            let row = CutReceipt(id:"\(i)",author:"two",tool:q.tool,operation:q.operation,fingerprint:q.fingerprint,
                                 sourceSlot:stamp.slot,slot:stamp.slot,before:i,after:i+1,sequence:ledger.sequence,frames:1,count:1,
                                 warnings:[],draftKey:nil,recorded:Date())
            ledger.results[q.key] = row
        }
        let persisted = try JSONDecoder().decode(CutLedger.self,from:JSONEncoder().encode(ledger))
        let earlier = try persisted.replay(request)
        try check(answer != nil && earlier == answer && !persisted.recent.contains(where:{ $0.id == answer?.id }) && persisted.recent.count == 200,
                  "D18 replay after two hundred newer receipts")
        let exposed = try await run("get_context",["operationID":request.operation],correct)
        try check(exposed["receipt"] != nil,"S6 receipt lookup by operationID")

        let desktop = try await interviewFixture(movie)
        defer { desktop.forgetSlot() }
        let source = desktop.project
        let draft = MCPDraft.open(source,model:desktop)
        defer { draft.close() }
        let end: [String:Any] = ["clip_id":source.clips[0].id.uuidString,"end":8.0]
        _ = try await MCPTools.call("trim_clip",end,model:desktop,client:nil,draft:draft)
        try check(desktop.project == source && draft.project.duration == 8, "E4 Magic stays in the draft")
        let off = try? await draft.commit(to:desktop,by:"local",operation:"offline"){ false }
        try check(off == nil && desktop.project == source,"E4 Magic checks connection at commit")
        let written = try await draft.commit(to:desktop,by:"local",operation:"one"){ true }
        let repeated = try await draft.commit(to:desktop,by:"local",operation:"one"){ true }
        try check(written == repeated && desktop.project.duration == 8 && desktop.edits.rounds.count == 1,
                  "D18 Magic commits once before visual playback")
        let other = try? await draft.commit(to:desktop,by:"local",operation:"stale"){ true }
        try check(other == nil,"D6 Magic stale proposal cannot rebase")
        _ = try await desktop.reverseCut(round:written.id,redo:false,request:.local("undo_round","magic"))
        try check(source == desktop.project,"D19 Magic undo")
        let job = try? await MCPTools.call("note_media",[:],model:desktop,client:one)
        let context = try await desktop.externalInterviews.call("get_context",[:],on:desktop,by:"one",connected:{ true })
        let jobs = context["sessionJobs"] as? [[String:Any]]
        try check(job == nil && jobs?.first?["status"] as? String == "failed" &&
                  jobs?.first?["undoable"] as? Bool == false,"E4 jobs independent from timeline history")
        let noName = try? await MCPTools.call("save_project",[:],model:desktop,client:one)
        try check(noName == nil, "E4 unsaved project does not report saved")
        let url = temp.appendingPathComponent("legacy.room")
        let bytes = try JSONEncoder().encode(SavedDocument(project:source,library:desktop.book,edits:nil))
        try bytes.write(to:url)
        desktop.saveForTest(to:url)
        let savedCopy = try Data(contentsOf:url.appendingPathExtension("v45-backup"))
        try check(bytes == savedCopy, "D17 v45 backup bytes unchanged")
        let ok = try await MCPTools.call("save_project",[:],model:desktop,client:one)
        let decoded = try JSONDecoder().decode(SavedDocument.self,from:Data(contentsOf:url))
        try check(ok.first?["text"] as? String == "Saved." && decoded.edits == desktop.edits, "D17 named save read back")
        // Losing the folder after saving cannot yield a successful receipt.
        let moved = temp.appendingPathComponent("moved")
        try FileManager.default.createDirectory(at:moved,withIntermediateDirectories:true)
        desktop.saveForTest(to:moved.appendingPathComponent("copy.room"))
        try FileManager.default.moveItem(at:moved,to:temp.appendingPathComponent("renamed"))
        let lost = try? await MCPTools.call("save_project",[:],model:desktop,client:one)
        try check(lost == nil,"E4 missing destination save reported")
        try checkWordRangeTools()
        try await checkExternalDiscovery(movie,one:one,two:two)
    }

    private static func checkExternalDiscovery(_ movie:URL,one:MCPServer.Client,two:MCPServer.Client) async throws {
        let model = try await interviewFixture(movie)
        defer { model.forgetSlot() }
        guard let asset = model.project.assets.first,
              let words = model.project.clips.first(where:{ $0.kind == .audio })?.captionTake?.words else {
            throw MCPToolError("Missing source fixture")
        }
        let sheet = SourceCaptions.make(words,partial:false,preserving:nil)
        model.mutate {
            $0.sourceCaptions = [asset.id:sheet]
            $0.clips = []
            $0.captions = nil
        }
        let initial = model.project
        let stamp = model.cutStamp
        let sourceID = asset.id.uuidString
        func json(_ name:String,_ args:[String:Any],_ client:MCPServer.Client) async throws -> Any {
            let output = try await MCPTools.call(name,args,model:model,client:client)
            return try JSONSerialization.jsonObject(with:Data((output.last?["text"] as? String ?? "").utf8))
        }
        func run(_ name:String,_ args:[String:Any],_ client:MCPServer.Client) async throws -> [String:Any] {
            guard let data = try await json(name,args,client) as? [String:Any] else {
                throw MCPToolError("Missing structured discovery result")
            }
            return data
        }
        let current = try await run("get_context",[:],one)
        let scopes = (current["discovery"] as? [String:Any])?["availableScopes"] as? [String]
        try verifyStudio(current["totalCandidates"] as? Int == 0 && scopes?.contains("project") == true,
                         "empty timeline exposes project discovery")
        let library = try await run("list_media",["offset":0,"limit":1],one)
        let items = library["items"] as? [[String:Any]]
        try verifyStudio(items?.first?["sourceID"] as? String == sourceID && items?.first?["hasTranscript"] as? Bool == true &&
                         items?.first?["onTimeline"] as? Bool == false,"paginated media includes unplaced sources and transcript status")
        let legacy = try await json("list_media",["event_id":"unassigned"],one) as? [[String:Any]]
        let transcript = try await run("get_content",["source":sourceID],one)
        try verifyStudio(legacy?.first?["id"] as? String == sourceID && (transcript["total"] as? Int ?? 0) > 0,
                         "legacy media array and full source transcript")

        let source = try model.interviewEvidence(scope:.asset(asset.id))
        try model.interview.present([try source.candidate("c1")],in:source)
        let isolated = try await run("read_list",[:],one)
        try verifyStudio(isolated["total"] as? Int == 0,"external discovery never reads the built-in selection list")
        model.interview.reset()

        let search = try await run("search_segments",["scope":"project","query":"","limit":2],one)
        guard let resultSet = search["resultSetID"] as? String, let candidates = search["items"] as? [[String:Any]],
              let id = candidates.first?["candidateID"] as? String else { throw MCPToolError("Missing project candidate") }
        let focused = try await run("search_content",["scope":"assets","sourceIDs":[sourceID],"query":""],one)
        let wordsForID = try await run("get_content",["candidateID":id,"resultSetID":resultSet],one)
        try verifyStudio(search["scopeKind"] as? String == "project" && candidates.first?["sourceID"] as? String == sourceID &&
                         focused["resultSetID"] as? String != resultSet && (wordsForID["total"] as? Int ?? 0) > 0,
                         "scoped search and word lookup retain their exact source and result set")
        let display = ["candidateIDs":[id],"resultSetID":resultSet] as [String:Any]
        let shown = try await run("present_segments",display,one)
        guard let listID = shown["listID"] as? String else { throw MCPToolError("Missing external list ID") }
        let list = try await run("read_list",["listID":listID],one)
        _ = try await run("get_context",[:],two)
        _ = try await run("search_segments",["scope":"project","query":""],two)
        let otherClient = try? await run("read_list",["listID":listID],two)
        let otherResult = try? await run("present_segments",display,two)
        try verifyStudio(shown["timelineChanged"] as? Bool == false && list["total"] as? Int == 1 &&
                         otherClient == nil && otherResult == nil,"only the presenting client can read or reuse a delivered result")
        let remoteWords = try await run("search_segments",["mode":"transcript","scope":"assets","sourceIDs":[sourceID]],one)
        guard let wordSet = remoteWords["resultSetID"] as? String,
              let first = (remoteWords["items"] as? [[String:Any]])?.first?["token"] as? String else {
            throw MCPToolError("Missing external word token")
        }
        let reason = "从素材原话中选择"
        let quoteArgs:[String:Any] = ["ranges":[["first":first,"last":first,"reason":reason]],"resultSetID":wordSet]
        let exact = try await run("present_segments",quoteArgs,one)
        let exactList = try await run("read_list",[:],one)
        let firstPick = (exactList["items"] as? [[String:Any]])?.first
        try verifyStudio(exact["count"] as? Int == 1 && firstPick?["reason"] as? String == reason &&
                         firstPick?["sourceID"] as? String == sourceID && model.project == initial,
                         "external exact quote carries its reason and source without a timeline edit")
        let draft = try await run("create_cut_draft",display.merging(["targetTimelineSlot":stamp.slot,"baseRevision":stamp.revision]) { a,_ in a },one)
        try verifyStudio(draft["draftID"] is String && draft["resultSetID"] as? String == resultSet &&
                         model.cutStamp == stamp && model.project == initial,
                         "empty timeline source draft uses verified candidates without writing")
        model.mutate { $0.fps = 25 }
        _ = try await run("get_context",[:],one)
        let stale = try? await run("get_content",["candidateID":id,"resultSetID":resultSet],one)
        let staleQuote = try? await run("present_segments",quoteArgs,one)
        try verifyStudio(stale == nil && staleQuote == nil,"external reads and exact ranges cannot reuse an old snapshot after a timeline change")

        // Put the only transcript past the first page. Compare the built-in read
        // cursor to the public MCP dispatcher, including their empty first page.
        let stills = (0..<12).map { i -> MediaAsset in
            var still = asset
            still.id = UUID()
            still.kind = .image
            still.name = "still-\(i)"
            still.path = movie.deletingLastPathComponent().appendingPathComponent(still.name+".jpg").path
            still.bookmark = nil
            return still
        }
        model.mutate { $0.assets.insert(contentsOf:stills,at:0) }
        let internalReads = AgentDiscoveryReads(discovery:AgentDiscovery(on:model,context:AgentTurnContext(model),
            messages:[],active:nil),initial:nil)
        _ = try internalReads.call("get_context",[:],on:model)
        _ = try await run("get_context",[:],one)
        let start:[String:Any] = ["scope":"project","query":""]
        let local = try internalReads.call("search_segments",start,on:model)
        let remote = try await run("search_segments",start,one)
        guard let offset = local["nextAssetOffset"] as? Int, offset == 12, remote["nextAssetOffset"] as? Int == offset,
              local["total"] as? Int == 0, remote["total"] as? Int == 0 else { throw MCPToolError("Empty discovery page") }
        var more = start
        more["assetOffset"] = offset
        let a = try internalReads.call("search_segments",more,on:model)
        let b = try await run("search_segments",more,one)
        let left = a["items"] as? [[String:Any]] ?? []
        let right = b["items"] as? [[String:Any]] ?? []
        try verifyStudio(!left.isEmpty && left.count == right.count && left.allSatisfy { $0["sourceID"] as? String == sourceID } &&
             left.compactMap { $0["text"] as? String } == right.compactMap { $0["text"] as? String } &&
             right.allSatisfy { $0["sourceID"] as? String == sourceID } &&
             a["nextAssetOffset"] == nil && b["nextAssetOffset"] == nil,
             "built-in and external MCP find the same source beyond twelve stills")
    }
}
