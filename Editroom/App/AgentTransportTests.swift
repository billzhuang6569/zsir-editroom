import Foundation

extension SelfTest {
    /// Offline peer for cases we should not try to induce on the user's CLI.
    /// The process receives only this fixture's fixed messages and toy replies.
    static func checkDialogTransport() async throws {
        guard TestRuntime.background else { throw MCPToolError("Background only") }
        let disk = FileManager.default
        let root = disk.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try disk.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? disk.removeItem(at:root) }
        let peer = root.appendingPathComponent("peer")
        let program = #"""
        #!/usr/bin/python3 -I
        import json, sys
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
        # Split the first reply, including a multi-byte character.
        s = (json.dumps(dict(id=hello['id'],result=dict(test='分')),ensure_ascii=False)+'\n').encode()
        sys.stdout.buffer.write(s[:-4])
        sys.stdout.buffer.flush()
        sys.stdout.buffer.write(s[-4:])
        sys.stdout.buffer.flush()
        read('initialized')
        start = read('thread/start')
        assert start['params']['ephemeral'] and start['params']['isolatedDynamicTools']
        reply(start,dict(isolatedDynamicTools=True,thread=dict(id='test',ephemeral=True),
              approvalPolicy='never',sandbox=dict(type='readOnly',networkAccess=False)))
        for t in ['first','stop','next']:
            job = read('turn/start')
            assert job['params']['threadId'] == 'test'
            reply(job,dict(turn=dict(id=t)))
            if t == 'next':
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
        try program.write(to:peer,atomically:true,encoding:.utf8)
        try disk.setAttributes([.posixPermissions:0o700],ofItemAtPath:peer.path)
        let skill = try InterviewSkill.load(),dialog = CodexDialog()
        defer { dialog.close() }
        let tools = InterviewTools.definitions(external:false,queryOnly:true)
        let facts = tools.filter { $0["name"] as? String == "get_context" }
        var executed = [String]()
        let handler:InterviewRun.Tool = { name,_ in executed.append(name);return ["ok":true] }
        let one = try await dialog.start(cli:peer,skill:skill,prompt:"first",reference:"fixture",tools:tools,tool:handler)
        let first = dialog.identity
        try verifyStudio(one.text == "reply first" && executed == ["get_context","search_segments"],
                         "split transport, one context and deduplicated tool calls")
        let stopped = Task { try await dialog.start(cli:peer,skill:skill,prompt:"stop",reference:"fixture",tools:facts,tool:handler) }
        for _ in 0..<100 where executed.count < 3 { try await Task.sleep(for:.milliseconds(10)) }
        dialog.cancel()
        var cancelled = false
        do { _ = try await stopped.value } catch is CancellationError { cancelled = true }
        let next = try await dialog.start(cli:peer,skill:skill,prompt:"again",reference:"fixture",tools:facts,tool:handler)
        try verifyStudio(cancelled && next.text == "reply next" && dialog.launches == 1 && dialog.completed == 2 &&
                         first == dialog.identity && executed == ["get_context","search_segments","get_context","get_context"],
                         "Stop interrupts only one turn, delayed calls and previous permissions never cross turns")
        dialog.close()
        let legacy = root.appendingPathComponent("legacy")
        try program.replacingOccurrences(of:"isolatedDynamicTools=True",with:"isolatedDynamicTools=False")
            .write(to:legacy,atomically:true,encoding:.utf8)
        try disk.setAttributes([.posixPermissions:0o700],ofItemAtPath:legacy.path)
        var refused = false
        do { _ = try await dialog.start(cli:legacy,skill:skill,prompt:"unused",reference:"fixture",tools:facts,tool:handler) }
        catch let error as MCPToolError { refused = error.message == CodexDialog.unsupported.message }
        try verifyStudio(refused && !dialog.connected && executed.count == 4,
                         "incompatible CLI stops before user text and editor data are sent")
    }
}
