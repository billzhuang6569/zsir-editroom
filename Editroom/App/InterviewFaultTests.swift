import Foundation

extension SelfTest {
    /// Does not read a real registration, change the user's MCP port, use a model or
    /// install a CLI. All external effects are confined to a new local fixture directory.
    static func checkInterviewFaults(_ movie: URL) async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("46A-\(UUID().uuidString)",isDirectory:true)
        try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:root) }
        let file = root.appendingPathComponent("media.mp4")
        try fm.copyItem(at:movie,to:file)
        let m = try await interviewFixture(file)
        defer { m.forgetSlot() }
        let initial = m.project, edits = m.edits
        let e = try m.interviewEvidence(scope:.timeline)
        let baseline = try CutDraft.make(CutRecipe(blocks:e.whole(["c1","c2"]),maximumMs:45000),in:e)
        func unchanged() -> Bool {
            m.project == initial && m.book.timelines.count == 1 && m.edits == edits &&
                m.interview.draft == nil && m.interviewMonitor == nil && m.undoableCut == nil
        }
        func check(_ ok: Bool, _ label: String) throws {
            guard ok, unchanged() else { throw MCPToolError("E4 failed: \(label)") }
            log("46A PASS E4 " + label)
        }
        // An opened .room can expose captions before the user has answered
        // macOS's access prompt. Transcript search stays in memory in that state.
        if let asset = initial.assets.first {
            m.media.forget(asset.id)
            m.media.expect([asset])
            let pending = try m.interviewEvidence(scope:.timeline)
            try check(!pending.candidates.isEmpty && pending.files.isEmpty && pending.resultSet == e.resultSet,
                      "caption lookup without opening media")
            var waiting = false
            do { try m.requireInterviewSource(.timeline) }
            catch { waiting = InterviewSession.message(error).contains(ui("载入","is loading")) }
            try check(waiting && (try? m.validateCut(baseline)) == nil,"loading media blocks playback, not the window")
            _ = await m.media.restore([asset])
            try m.requireInterviewSource(.timeline)
            try check((try? m.validateCut(baseline)) != nil,"media became available")
        }
        let skill = try InterviewSkill.load()
        let toolset = InterviewTools.definitions(external:false)
        let claim = #"{"type":"item.completed","item":{"type":"agent_message","text":"已完成。就这版"}}"#
        let done = #"{"type":"turn.completed"}"#
        let event = Data((claim + "\n" + done + "\n").utf8)
        var stream = InterviewEvents()
        for byte in event { stream.feed(Data([byte])) }
        stream.finish()
        try check(stream.text == "已完成。就这版" && stream.completed && !stream.failed,"split JSON and UTF-8 events")
        stream.feed(Data("{\"type\":".utf8)); stream.finish()
        try check(stream.failed,"incomplete JSON after completed")
        var huge = InterviewEvents()
        huge.feed(Data(repeating:32,count:(8 << 20)+1))
        try check(huge.failed,"oversized partial output bounded")
        var failed = InterviewEvents()
        failed.feed(Data(("{\"type\":\"turn.failed\"}\n" + done).utf8))
        failed.finish()
        try check(failed.failed && failed.completed,"late completion cannot mask failure")
        let executable = root.appendingPathComponent("fixture-cli")
        for (kind,command,want) in [
            ("missing","",ui("无法启动","could not start")),
            ("login","echo 'sign in required' >&2; exit 1",ui("登录","Sign in")),
            ("model","echo 'model access forbidden' >&2; exit 1",ui("模型","model")),
            ("tools","echo 'MCP startup failed' >&2; exit 2",ui("工具","tools")),
            ("quota","echo 'usage limit' >&2; exit 1",ui("额度","usage limit")),
            ("message","echo '\(claim)'; echo '\(done)'",ui("证据","verifiable edit")),
            ("empty","exit 0",ui("证据","verifiable edit")),
            ("partial","echo '\(claim)'; echo '\(done)'; exit 8",ui("退出码 8","exit 8")),
            ("timeout","exec /bin/sleep 8",ui("没有响应","timed out")),
            ("cancel","exec /bin/sleep 8","取消")
        ] {
            if !command.isEmpty {
                try ("#!/bin/sh\n/bin/cat >/dev/null\n"+command+"\n").write(to:executable,atomically:true,encoding:.utf8)
                try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:executable.path)
            }
            let run = InterviewRun()
            let t = InterviewTurn(evidence:e,prompt:"剪一版")
            if kind == "partial" {
                run.testToolCalls = [("get_context",[:]),("search_segments",[:]),
                                     ("create_cut_draft",["candidateIDs":["c1","c2"]]),
                                     ("revise_cut_draft",["segmentID":"s2","candidateID":"c4"]),
                                     ("revise_cut_draft",["segmentID":"s2","candidateID":"c2"])]
            }
            if kind == "timeout" { run.testDeadline = 0.3 }
            if kind == "cancel" {
                Task { try? await Task.sleep(for:.milliseconds(300)); run.stop() }
            }
            var detail = ""
            do {
                _ = try await run.start(cli:executable,skill:skill,prompt:"测试",reference:t.guide,tools:toolset) { try t.call($0,$1) }
            } catch is CancellationError { detail = "取消" }
            catch { detail = InterviewSession.message(error) }
            try check(detail.contains(want) && (kind != "partial" || (t.draft?.version == 3 && t.problems.isEmpty)),
                      kind == "partial" ? "D10 nonzero after 3 proposals rejected" : "CLI \(kind)")
        }
        // Simulate media loss and a replacement only on the private copy.
        let stash = root.appendingPathComponent("moved.mp4")
        try fm.moveItem(at:file,to:stash)
        try check((try? m.validateCut(baseline)) == nil,"offline media")
        try Data("other asset".utf8).write(to:file,options:.withoutOverwriting)
        try check((try? m.validateCut(baseline)) == nil,"different media at same path")
        try fm.removeItem(at:file)
        try fm.moveItem(at:stash,to:file)
        try check((try? m.validateCut(baseline)) != nil,"same original available again")
        let first = ContentSelection(e.doc,e.candidates[0].words)
        let third = ContentSelection(e.doc,e.candidates[2].words)
        m.inspectorSection = .content
        m.contentSession.load(e.doc,select:first)
        try m.interview.collect(first,on:m)
        m.contentSession.load(e.doc,select:third)
        try m.interview.collect(third,on:m)
        let picked = try m.interviewEvidence(scope:m.interview.scope(on:m))
        guard picked.candidates.map(\.text) == [first.text,third.text], picked.hits("降价").isEmpty,
              m.interview.draft?.plan.segments.map(\.text) == [first.text,third.text],
              picked.resultSet == m.interview.draft?.evidence.resultSet,
              !m.interview.canApply, m.project == initial else { throw MCPToolError("手选段落范围") }
        let fourth = ContentSelection(e.doc,e.candidates[3].words)
        m.contentSession.load(e.doc,select:fourth)
        try m.interview.collect(fourth,on:m)
        guard let triple = m.interview.draft else { throw MCPToolError("没有三段草稿") }
        let removal = "保留第一段和第三段的原话，整段删掉第二段，把剩下两段直接连起来，给我听。"
        guard InterviewIntent.removal(removal)?.index == 1 else { throw MCPToolError("段落删除意图") }
        try await m.interview.submit(removal,on:m)
        guard let pair = m.interview.draft, pair.id == triple.id, pair.version == triple.version+1,
              pair.plan.segments.map(\.id) == ["s1","s3"], pair.plan.segments[0].intervals == triple.plan.segments[0].intervals,
              pair.plan.segments[1].intervals == triple.plan.segments[2].intervals, m.interviewMonitor != nil,
              m.interview.removedSegment?.text == third.text else { throw MCPToolError("删除错段或改动剪点") }
        m.stopInterviewPreview()
        let boundary = pair.evidence.time.seconds(pair.plan.segments[0].frames)
        m.interview.completedPreview(pair.key,range:0..<boundary)
        guard m.interview.draft?.heard == Set(["s1"]) else { throw MCPToolError("试听计数不符") }
        try await m.interview.submit("加回来",on:m)
        guard let restored = m.interview.draft, restored.id == triple.id, restored.version == triple.version + 2,
              restored.plan.digest == triple.plan.digest, restored.plan.clips == triple.plan.clips,
              m.interviewMonitor != nil, !m.interview.canApply else { throw MCPToolError("加回未恢复原始剪点") }
        m.stopInterviewPreview()
        m.interview.reset()
        try check(true,"remove middle and restore exact edit with a new preview")
        m.contentSession.reset(); m.inspectorSection = .details
        try check(true,"manual transcript picks → assistant, excluded middle remains unsearchable")
        let invalidApply: Void? = try? await m.interview.submit("就这版",on:m)
        try check(invalidApply == nil,"no preview cannot apply")
        try await checkLocalTransport(m,root:root)
        try check(true,"real registered MCP roundtrip and disconnect")
        try m.auditionCut(baseline.plan.project,range:0..<baseline.duration,label:"test",id:baseline.key)
        try await Task.sleep(for:.milliseconds(300))
        guard m.interviewMonitor != nil else { throw MCPToolError("试听未启动") }
        m.mutate { $0.clips[0].fadeOut = 0.25 }
        let changed = m.project
        let stale = try? await m.applyShortCut(baseline,request:.local("apply_cut_draft",baseline.key))
        guard m.interviewMonitor == nil, m.project == changed, m.edits.results == edits.results,
              stale == nil, m.book.timelines.count == 1 else { throw MCPToolError("试听被并发写入覆盖") }
        log("46A PASS E4 hand edit during playback stops monitor and rejects old draft")
    }

    private static func checkLocalTransport(_ m: EditorModel,root: URL) async throws {
        let server = MCPServer.shared, agent = AgentConnect.shared
        let oldHome = agent.home
        agent.home = root
        defer { server.stop(); agent.home = oldHome }
        for client in [AgentApp.chatgpt, .claudeCode] {
            let prompt = try agent.installationPrompt(for:client)
            let identity = try String(contentsOf:agent.registrations.file(client.connectionName),encoding:.utf8)
            let launcher = agent.registrations.folder.deletingLastPathComponent()
                .appendingPathComponent(client == .chatgpt ? "tancut-mcp" : "claude-code/tancut-mcp")
            let script = try String(contentsOf:launcher,encoding:.utf8)
            guard prompt.contains("/bin/sh"),prompt.contains(try CutHash.json([launcher.path])),
                  prompt.contains("get_context"),!prompt.contains(identity),!script.contains(identity),
                  script.contains("--from "+client.connectionName),script.contains("TANCUT_CONNECTION") else {
                throw MCPToolError("Invalid external installation instructions")
            }
        }
        log("DISCOVERY registered Codex and Claude Code launchers, no credential on clipboard")
        let grant = try String(contentsOf:agent.registrations.file("codex"),encoding:.utf8)
        try server.startInteroperabilityTest(m)
        for _ in 0..<125 where server.localEndpoint == nil { try await Task.sleep(for:.milliseconds(25)) }
        guard let addr = server.localEndpoint, let url = URL(string:addr) else { throw MCPToolError("本机测试端口不可用") }
        let network = URLSession(configuration:.ephemeral)
        defer { network.invalidateAndCancel() }
        var session: String?
        func post(_ method: String, _ params: [String:Any], origin: String? = nil) async throws -> (Int,[String:Any]) {
            var r = URLRequest(url:url,timeoutInterval:5)
            r.httpMethod = "POST"
            r.setValue("application/json",forHTTPHeaderField:"Content-Type")
            r.setValue("codex",forHTTPHeaderField:"X-TanCut-From")
            r.setValue("Bearer " + grant,forHTTPHeaderField:"Authorization")
            r.setValue(session,forHTTPHeaderField:"Mcp-Session-Id")
            r.setValue(origin,forHTTPHeaderField:"Origin")
            r.httpBody = try JSONSerialization.data(withJSONObject:["jsonrpc":"2.0","method":method,"id":1,"params":params])
            let (data,raw) = try await network.data(for:r)
            guard let response = raw as? HTTPURLResponse else { throw MCPToolError("MCP transport") }
            if method == "initialize" { session = response.value(forHTTPHeaderField:"Mcp-Session-Id") }
            let object = (try? JSONSerialization.jsonObject(with:data) as? [String:Any]) ?? [:]
            return (response.statusCode,object)
        }
        let blocked = try await post("initialize",[:],origin:"https://remote.invalid")
        let hello = try await post("initialize",["protocolVersion":"2025-03-26","clientInfo":["name":"Codex","version":"test"]])
        let call: [String:Any] = ["name":"get_context","arguments":[String:String]()]
        let context = try await post("tools/call",call)
        guard blocked.0 == 403, hello.0 == 200, hello.1["result"] != nil,
              let key = session, server.clients[key]?.registration != nil,
              let body = context.1["result"] as? [String:Any], body["isError"] as? Bool == false,
              let rows = body["content"] as? [[String:String]], let json = rows.first?["text"],
              json.contains(m.cutStamp.projectID) else { throw MCPToolError("D11 handshake") }
        func invoke(_ name:String,_ args:[String:Any]) async throws -> [String:Any] {
            let response = try await post("tools/call",["name":name,"arguments":args])
            guard let result = response.1["result"] as? [String:Any],result["isError"] as? Bool == false,
                  let rows = result["content"] as? [[String:String]],let text = rows.first?["text"],
                  let data = try JSONSerialization.jsonObject(with:Data(text.utf8)) as? [String:Any] else {
                throw MCPToolError("Discovery transport failed: "+name)
            }
            return data
        }
        let catalogue = try await post("tools/list",[:])
        let listed = (catalogue.1["result"] as? [String:Any])?["tools"] as? [[String:Any]] ?? []
        let tools = AgentDiscoveryReads.tools.union(["present_segments","create_cut_draft"])
        for entries in [listed,EditingWire.tools] {
            let names = entries.compactMap { $0["name"] as? String }
            guard tools.isSubset(of:Set(names)),Set(names).count == names.count else { throw MCPToolError("D11 catalogue mismatch") }
        }
        let stamp = m.cutStamp
        let media = try await invoke("list_media",["offset":0])
        guard let rows = media["items"] as? [[String:Any]],let source = rows.first?["sourceID"] as? String,
              source == m.project.assets.first?.id.uuidString else { throw MCPToolError("Discovery catalog mismatch") }
        let search = try await invoke("search_segments",["scope":"assets","sourceIDs":[source],"query":"降价"])
        guard let hits = search["items"] as? [[String:Any]], let id = hits.first?["candidateID"] as? String,
              let result = search["resultSetID"] as? String else { throw MCPToolError("D11 scoped search") }
        let words = try await invoke("get_content",["candidateID":id,"resultSetID":result])
        let displayArgs:[String:Any] = ["candidateIDs":[id],"resultSetID":result]
        // The rejected "apply" above left a built-in conversation open. A remote
        // presentation cannot replace it. Ending that conversation permits retry.
        let previous = m.interview.messageID
        let blockedDisplay = try await post("tools/call",["name":"present_segments","arguments":displayArgs])
        guard (blockedDisplay.1["result"] as? [String:Any])?["isError"] as? Bool == true,
              m.interview.messageID == previous, m.interview.board == nil, m.cutStamp == stamp else {
            throw MCPToolError("MCP overwrote an active conversation")
        }
        m.interview.reset()
        let display = try await invoke("present_segments",displayArgs)
        let list = try await invoke("read_list",[:])
        guard (words["total"] as? Int ?? 0) > 0, display["timelineChanged"] as? Bool == false,
              list["total"] as? Int == 1, m.cutStamp == stamp else { throw MCPToolError("D11 list or evidence mismatch") }
        m.interview.reset()
        log("DISCOVERY HTTP tools/list → list_media → asset search → words → presentation → read_list, no edit")
        try agent.registrations.revoke("codex")
        server.revoke("codex")
        let after = try await post("tools/call",call)
        guard after.1["error"] != nil, server.clients[key] == nil else { throw MCPToolError("D11 disconnect") }
    }
}
