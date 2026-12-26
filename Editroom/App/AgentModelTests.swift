import Foundation
import AppKit
import SwiftUI

extension SelfTest {
    /// Only the opt-in modes use a real account. No project, reference text,
    /// source files, paths or earlier user messages are ever read by the peers.
    static func checkAgentModels() async throws {
        guard TestRuntime.background, TestRuntime.silent else { throw MCPToolError("Requires silent test mode") }
        let args = CommandLine.arguments
        let live:EditingAgent? = args.contains("--codex") ? .codex : (args.contains("--claude62") ? .claude : nil)
        let disk = FileManager.default
        let root = disk.temporaryDirectory.appendingPathComponent("picker-"+UUID().uuidString)
        try disk.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        defer { try? disk.removeItem(at:root) }
        let peer = root.appendingPathComponent("peer")
        if live == nil {
            try modelPeer.write(to:peer,atomically:true,encoding:.utf8)
            try disk.setAttributes([.posixPermissions:0o700],ofItemAtPath:peer.path)
        }
        let skill = try InterviewSkill.load()
        let tools = InterviewTools.definitions(external:false,queryOnly:true).filter { $0["name"] as? String == "get_context" }
        let session = InterviewSession()
        let d = session.dialog
        defer { d.close() }
        let agents = live.map { [$0] } ?? EditingAgent.allCases
        for agent in agents {
            let cli = try live == nil ? peer : agent.requireCLI()
            session.selectAgent(agent)
            let rows = try await CodexDialog.models(agent:agent,cli:cli)
            try verifyStudio(rows.count >= 2 && Set(rows.map(\.id)).count == rows.count &&
                             rows.allSatisfy{ !$0.title.isEmpty } && !d.connected,
                             "\(agent.title) returns \(rows.count) models, no conversation started")
            if live == nil {
                try verifyStudio(rows.map(\.id) == ["first","second"],"pagination, aliases and hidden/duplicate filtering")
            }
            let defaultModel = rows.first(where:\.recommended) ?? rows[0]
            let second = rows.first(where:{ $0.id != defaultModel.id })!
            let turns:[EditingModel?] = [defaultModel,second,nil]
            let starts = d.launches
            var identity:CodexDialog.Identity?
            for (index,target) in turns.enumerated() {
                session.selectModel(target)
                let prompt = index == 0 ? "请记住本次测试的暗号「海棠」。调用 get_context 后只回复暗号。" :
                    "请先调用 get_context，再只回复我们上一轮约定的暗号。"
                let answer = try await d.start(cli:cli,skill:skill,prompt:prompt,
                    reference:"This is a non-editing, synthetic memory test. Call get_context then answer the user's question. Do not search for media.",
                    tools:tools) { name,_ in
                    guard name == "get_context" else { throw AgentBoard.stale }
                    return ["source":"test","revision":index,"write":false]
                }
                if identity == nil { identity = d.identity }
                let expected = target?.id ?? defaultModel.id
                try verifyStudio(answer.text.contains("海棠") && answer.calls == ["get_context"] && d.identity == identity &&
                                 d.connected && d.launches == starts+1 && d.selected == target &&
                                 (agent == .claude && live != nil || answer.model == expected),
                                 "\(agent.title) turn \(index+1) keeps context on one process and one thread, model \(answer.model ?? "default")")
            }
            guard live == nil else { continue }
            session.selectModel(second)
            session.selectAgent(agent == .codex ? .claude : .codex)
            try verifyStudio(!d.connected && d.agent != agent && d.selected == session.selectedModel,
                             "changing agent closes old thread, model stays scoped to provider")
            session.selectAgent(agent)
            try verifyStudio(session.selectedModel == second && d.selected == second,"switching back restores the provider’s selection")
        }
        if live == nil {
            session.selectAgent(.claude)
            session.selectModel(nil)
            // An unexpected shell, extra server or unauthorised callback must
            // never gain access to the project.
            let unsafe = root.appendingPathComponent("unsafe")
            try modelPeer.replacingOccurrences(of:"['mcp__tancut__get_context']",with:"['Bash','mcp__tancut__get_context']")
                .write(to:unsafe,atomically:true,encoding:.utf8)
            try disk.setAttributes([.posixPermissions:0o700],ofItemAtPath:unsafe.path)
            var touched = false, refused = false
            do {
                _ = try await d.start(cli:unsafe,skill:skill,prompt:"fixture",reference:"none",tools:tools) { _,_ in
                    touched = true; return [:]
                }
            } catch { refused = true }
            try verifyStudio(refused && !touched && !d.connected,"unexpected tool exposure interrupts Claude before any editor read")
        }
        TestRuntime.verify()
        log("AGENT MODEL PASS")
    }

    private static let modelPeer = #"""
    #!/usr/bin/python3 -I
    import sys,json
    def read():
        return json.loads(sys.stdin.readline())
    def send(**value):
        print(json.dumps(value),flush=True)
    def ack(request,**data):
        send(id=request["id"],result=data)
    def success(request,**data):
        send(type="control_response",response=dict(subtype="success",request_id=request["request_id"],response=data))
    def mcp(i,method,**data):
        send(type="control_request",request_id=str(i),request=dict(subtype="mcp_message",server_name="tancut",
            message=dict(id=i,jsonrpc="2.0",method=method,params=data)))
        return read()["response"]["response"]["mcp_response"]["result"]
    hello=read()
    if "app-server" in sys.argv:
        ack(hello,ok=True)
        assert read()["method"]=="initialized"
        job=read()
        if job["method"]=="model/list":
            assert not job["params"]["includeHidden"]
            ack(job,data=[dict(model="first",isDefault=True),dict(model="hidden",hidden=True)],nextCursor="more")
            job=read()
            assert job["params"]["cursor"]=="more"
            ack(job,data=[dict(model="first"),dict(model="second",displayName="Second")])
        else:
            assert job["method"]=="thread/start"
            ack(job,isolatedDynamicTools=True,thread=dict(id="fixture",ephemeral=True),model="first",
                approvalPolicy="never",sandbox=dict(type="readOnly",networkAccess=False))
            for n,model in enumerate(["first","second","first"]):
                turn=str(n)
                request=read()
                assert request["method"]=="turn/start" and request["params"]["model"]==model
                assert "effort" not in request["params"]
                ack(request,turn={"id":turn})
                p=dict(threadId="fixture",turnId=turn)
                send(id=turn,method="item/tool/call",params=dict(**p,tool="get_context",callId=turn,arguments={}))
                assert read()["result"]["success"]
                send(method="item/completed",params=dict(**p,item=dict(type="agentMessage",text="海棠")))
                send(method="turn/completed",params=dict(threadId="fixture",turn=dict(id=turn,status="completed")))
    else:
        assert "--restricted" in sys.argv and "--no-session-persistence" in sys.argv
        assert "--strict-mcp-config" in sys.argv and sys.argv[sys.argv.index("--tools")+1]==""
        assert hello["request"]["subtype"]=="initialize"
        assert mcp(1,"initialize",protocolVersion="test")["protocolVersion"]=="test"
        spec=mcp(2,"tools/list")
        assert {"get_context","show_agent_lane","prepare_edit","suggest_next","respond_to_plan","inspect_audio","inspect_coverage","propose_caption_repair"} <= {x["name"] for x in spec["tools"] if x["description"]}
        success(hello,models=[dict(value=m,displayName=m.title()) for m in ["default","first","first","second"]])
        for n,model in enumerate(["first","second",None]):
            request=read()
            assert request["request"]==dict(subtype="set_model",model=model)
            success(request,model=model)
            user=read()
            assert user["type"]=="user"
            send(type="system",subtype="init",session_id="test-claude",model=model or "first",
                 tools=['mcp__tancut__get_context'],mcp_servers=[dict(name="tancut",status="connected")])
            assert mcp(3,"tools/call",name="search_segments",arguments={})["isError"]
            assert not mcp(4,"tools/call",name="get_context",arguments={})["isError"]
            assert mcp(4,"tools/call",name="get_context",arguments={})["isError"]
            send(type="result",session_id="test-claude",subtype="success",is_error=False,result="海棠")
    sys.stdin.readline()
    """#
}

extension SelfTest {
    /// Explicit CLI discovery only. Mount the real panel at its two shipped
    /// widths and exercise the picker through local AppKit mouse events.
    static func checkAgentPicker(_ url:URL,dir:URL) async throws {
        guard TestRuntime.background,TestRuntime.silent else { throw MCPToolError("Silent test required") }
        let m = try await interviewFixture(url,transcript:sourceExample)
        let s = m.interview
        defer { s.dialog.close(); m.forgetSlot() }
        m.renameTimeline(m.book.current.slot,to:ui("访谈原版","Interview"))
        let e = try m.interviewEvidence(scope:.timeline)
        try s.present([e.candidates[0]],in:e,prompt:ui("选出一句重点。","Pick one highlight."))
        let board = s.board?.id
        let agent:EditingAgent = CommandLine.arguments.contains("--claude62") ? .claude : .codex
        let catalog = try await CodexDialog.models(agent:agent,cli:agent.requireCLI())
        guard let first = catalog.first else { throw agent.unavailable }
        let compact = UIStrings.english
        let width:CGFloat = compact ? 320 : 384
        let panel = InterviewPanel(model:m,session:s,compact:false,narrow:width < 368)
        try await studioSnapshot(panel,width:width,height:630,url:dir.appendingPathComponent("00-initial.jpg"),dragSurface:true) { host in
            guard let window = host.window else { throw MCPToolError("Missing window") }
            TestRuntime.enableLocalDragEvents(window)
            var counter = 0
            @MainActor func click(_ key:String) async throws {
                var rect:CGRect?
                for _ in 0..<150 {
                    try await Task.sleep(for:.milliseconds(70))
                    host.layoutSubtreeIfNeeded()
                    TestRuntime.verify()
                    if let found = MagicAnchors.rect(key),found.width > 0,found.height > 0 { rect = found; break }
                }
                guard let r = rect, r.minX >= -0.1, r.maxX <= width+0.1 else {
                    try studioFrame(host,dir.appendingPathComponent("failed.jpg"))
                    throw MCPToolError("Inaccessible control "+key)
                }
                for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                    counter += 1
                    guard let event = NSEvent.mouseEvent(with:type,location:CGPoint(x:r.midX,y:r.midY),modifierFlags:[],
                        timestamp:CACurrentMediaTime(),windowNumber:window.windowNumber,context:nil,eventNumber:counter,
                        clickCount:1,pressure:type == .leftMouseUp ? 0 : 1) else { throw MCPToolError("Event missing") }
                    window.sendEvent(event)
                    try await Task.sleep(for:.milliseconds(45))
                }
                try await Task.sleep(for:.milliseconds(280))
            }
            s.selectAgent(agent)
            try await Task.sleep(for:.milliseconds(460))
            try verifyStudio(MagicAnchors.rect("agent.provider")?.midX ?? 0 > width*0.5,"agent menu in the header on the right")
            try await click("agent.model")
            for _ in 0..<150 where MagicAnchors.rect("agent.choice."+first.id) == nil {
                try await Task.sleep(for:.milliseconds(80))
            }
            try await Task.sleep(for:.milliseconds(200))
            try studioFrame(host,dir.appendingPathComponent("01-choices.jpg"))
            try await click("agent.choice."+first.id)
            try verifyStudio(s.selectedModel == first && s.board?.id == board && s.dialog.launches == 0,
                             "native picker selects the displayed model, keeps the card and sends nothing")
            try studioFrame(host,dir.appendingPathComponent("02-selected.jpg"))
            try await click("agent.model")
            try await click("agent.choice.")
            try verifyStudio(s.selectedModel == nil && s.board?.id == board,"resetting to CLI default is reversible")
        }
        log("AGENT PICKER PASS")
    }
}
