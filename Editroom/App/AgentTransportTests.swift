import Foundation

extension SelfTest {
    /// Offline peer for cases we should not try to induce on the user's CLI.
    /// The process receives only this fixture's fixed messages and toy replies.
    private static func simulatedClient(in root:URL,whole:Bool) throws -> URL {
        guard TestRuntime.background else { throw MCPToolError("Background only") }
        let disk = FileManager.default
        let peer = root.appendingPathComponent("peer")
        var program = #"""
        #!/usr/bin/python3 -I
        import json, sys, time
        from pathlib import Path
        def read(method=None):
            value = json.loads(sys.stdin.readline())
            if method: assert value['method'] == method
            return value
        def send(value):
            sys.stdout.write(json.dumps(value)+'\n')
            sys.stdout.flush()
        def reply(request, result):
            send(dict(id=request['id'], result=result))
        def tool(turn, call, name, permitted):
            send(dict(id='rpc-'+call,method='item/tool/call',
                 params=dict(threadId='test',turnId=turn,callId=call,tool=name,arguments={})))
            value = read()
            assert value['result']['success'] == permitted
        def finish(turn,status):
            send(dict(method='turn/completed',params=dict(threadId='test',turn=dict(id=turn,status=status))))
        hello = read('initialize')
        if Path(sys.argv[0]).name == 'retry':
            marker = Path(sys.argv[0]).with_suffix('.started')
            if not marker.exists():
                marker.touch()
                sys.exit(0)
        # Split the first reply, including a multi-byte character.
        s = (json.dumps(dict(id=hello['id'],result=dict(test='分')),ensure_ascii=False)+'\n').encode()
        sys.stdout.buffer.write(s[:-4])
        sys.stdout.buffer.flush()
        sys.stdout.buffer.write(s[-4:])
        sys.stdout.buffer.flush()
        read('initialized')
        start = read('thread/start')
        assert start['params']['ephemeral'] and start['params']['isolatedDynamicTools']
        specs={x["name"]:x for x in start["params"]["dynamicTools"]}
        assert all(k in specs and specs[k]["description"] for k in ["suggest_next","show_agent_lane","prepare_edit","respond_to_plan","inspect_audio","inspect_coverage","propose_caption_repair"])
        assert "show_agent_lane" in start["params"]["developerInstructions"]
        reply(start,dict(isolatedDynamicTools=True,thread=dict(id='test',ephemeral=True),
              approvalPolicy='never',sandbox=dict(type='readOnly',networkAccess=False)))
        for t in ['first','stop','next']:
            job = read('turn/start')
            assert job['params']['threadId'] == 'test'
            assert 'effort' not in job['params']
            if t == 'first':
                assert 'resume fixture' in str(job)
                time.sleep(0.06)
            reply(job,dict(turn=dict(id=t)))
            if t == 'first': time.sleep(0.06)
            if t == 'next':
                for turn in ('stop',t):
                    send(dict(method='error',params=dict(threadId='test',turnId=turn,willRetry=True,error=dict(message="network"))))
                finish('stop','completed')
                tool('stop','delayed','get_context',False)
                tool(t,'outside','search_segments',False)
            tool(t,'a','get_context',True)
            if t == 'first':
                tool(t,'a','get_context',False)
                tool(t,'b','search_segments',True)
            if t == 'stop':
                signal = read('turn/interrupt')
                assert signal['params']['turnId'] == t
                reply(signal,{})
                finish(t,'interrupted')
            else:
                send(dict(method='item/completed',params=dict(threadId='test',turnId=t,
                     item=dict(type='agentMessage',text='reply '+t))))
                finish(t,'completed')
        sys.stdin.readline()
        """#
        if whole {
            program = String(program.prefix(upTo:program.range(of:"for t in [")!.lowerBound)) + #"""
            job = read('turn/start')
            assert '@ref1' in str(job)
            reply(job,dict(turn=dict(id='whole')))
            tool('whole','a','get_context',True)
            send(dict(id='rpc-b',method='item/tool/call',params=dict(threadId='test',turnId='whole',callId='b',
                     tool='prepare_edit',arguments=dict(wholeReferences=True))))
            assert read()['result']['success']
            finish('whole','completed')
            sys.stdin.readline()
            """#
        }
        try program.write(to:peer,atomically:true,encoding:.utf8)
        try disk.setAttributes([.posixPermissions:0o700],ofItemAtPath:peer.path)
        return peer
    }

    static func wholeReferenceClient(in root:URL) throws -> URL {
        try simulatedClient(in:root,whole:true)
    }

    static func checkDialogTransport() async throws {
        let disk = FileManager.default
        let root = disk.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try disk.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? disk.removeItem(at:root) }
        let peer = try simulatedClient(in:root,whole:false)
        let skill = try InterviewSkill.load(),dialog = CodexDialog()
        defer { dialog.close() }
        let tools = InterviewTools.definitions(external:false,queryOnly:true)
        let facts = tools.filter { $0["name"] as? String == "get_context" }
        var executed = [String]()
        let handler:InterviewRun.Tool = { name,_ in executed.append(name);return ["ok":true] }
        dialog.prewarm(cli:peer,skill:skill)
        dialog.prewarm(cli:peer,skill:skill)
        for _ in 0..<200 where !dialog.connected { try await Task.sleep(for:.milliseconds(10)) }
        let first = dialog.identity
        try verifyStudio(first != nil && dialog.launches == 1 && dialog.completed == 0 && executed.isEmpty,
                         "warmup starts one isolated connection without submitting a turn")
        var phases:[CodexDialog.Phase] = []
        var waitingBeforeTool = false
        let one = try await dialog.start(cli:peer,skill:skill,prompt:"first",reference:"fixture",tools:tools,
                                         recovery:"resume fixture",onPhase:{ phase in
            phases.append(phase)
            waitingBeforeTool = phase == .waiting && executed.isEmpty
        },tool:handler)
        let timing = dialog.lastTimings
        try verifyStudio(one.text == "reply first" && executed == ["get_context","search_segments"] &&
                         dialog.identity == first && phases == [.waiting] && waitingBeforeTool,
                         "first send reuses the warm thread, carries recovery and enters model wait before tools")
        try verifyStudio(timing.connection != nil && timing.ready != nil && timing.acknowledged != nil && timing.firstTool != nil &&
                         (timing.ready ?? -1) < (timing.acknowledged ?? -1) &&
                         (timing.acknowledged ?? -1) < (timing.firstTool ?? -1) &&
                         (timing.firstTool ?? -1) <= one.elapsed,
                         "connection, send wait, acknowledgement and first tool timings are separate")
        let stopped = Task { try await dialog.start(cli:peer,skill:skill,prompt:"stop",reference:"fixture",tools:facts,tool:handler) }
        for _ in 0..<100 where executed.count < 3 { try await Task.sleep(for:.milliseconds(10)) }
        dialog.cancel()
        var cancelled = false
        do { _ = try await stopped.value } catch is CancellationError { cancelled = true }
        let next = try await dialog.start(cli:peer,skill:skill,prompt:"again",reference:"fixture",tools:facts,
                                          onPhase:{ phases.append($0) },tool:handler)
        try verifyStudio(dialog.lastTimings.retries == 1 && phases.last == .retrying,
                         "only current-turn automatic retries change the indicator")
        try verifyStudio(cancelled && next.text == "reply next" && dialog.launches == 1 && dialog.completed == 2 &&
                         first == dialog.identity && executed == ["get_context","search_segments","get_context","get_context"],
                         "Stop interrupts only one turn, delayed calls and previous permissions never cross turns")
        dialog.close()
        let legacy = root.appendingPathComponent("legacy")
        try String(contentsOf:peer,encoding:.utf8).replacingOccurrences(of:"isolatedDynamicTools=True",with:"isolatedDynamicTools=False")
            .write(to:legacy,atomically:true,encoding:.utf8)
        try disk.setAttributes([.posixPermissions:0o700],ofItemAtPath:legacy.path)
        var refused = false
        do { _ = try await dialog.start(cli:legacy,skill:skill,prompt:"unused",reference:"fixture",tools:facts,tool:handler) }
        catch let error as MCPToolError { refused = error.message == CodexDialog.unsupported.message }
        try verifyStudio(refused && !dialog.connected && executed.count == 4,
                         "incompatible CLI stops before user text and editor data are sent")

        let overlap = CodexDialog()
        defer { overlap.close() }
        overlap.prewarm(cli:peer,skill:skill)
        phases = []
        _ = try await overlap.start(cli:peer,skill:skill,prompt:"first",reference:"fixture",tools:tools,
                                    recovery:"resume fixture",onPhase:{ phases.append($0) },tool:handler)
        try verifyStudio(overlap.launches == 1 && overlap.completed == 1 && phases == [.connecting,.waiting],
                         "sending during warmup joins one startup and submits one turn")

        let retryPeer = root.appendingPathComponent("retry")
        try disk.copyItem(at:peer,to:retryPeer)
        overlap.close()
        overlap.prewarm(cli:retryPeer,skill:skill)
        phases = []
        _ = try await overlap.start(cli:retryPeer,skill:skill,prompt:"first",reference:"fixture",tools:tools,
                                    recovery:"resume fixture",onPhase:{ phases.append($0) },tool:handler)
        try verifyStudio(disk.fileExists(atPath:retryPeer.appendingPathExtension("started").path) &&
                         overlap.completed == 2 && phases == [.connecting,.waiting],
                         "first send retries a failed speculative connection before submitting the turn")

        overlap.close()
        overlap.prewarm(cli:peer,skill:skill)
        overlap.configure(.claude,model:nil)
        await Task.yield()
        try verifyStudio(overlap.agent == .claude && !overlap.connected,
                         "changing provider invalidates a speculative Codex connection")
    }
}
