import AppKit
import SwiftUI
import WebKit
import QuartzCore

extension SelfTest {
    private static func checkComposerPlayback(_ url:URL,dir:URL) async throws {
        let m = try await interviewFixture(url,transcript:agentTranscript)
        defer { m.pause(); m.engine.unload(); m.forgetSlot() }
        let s = m.interview
        m.showAgentPanel(true)
        // Keyboard routing needs an editor window, not the drag test's floating panel.
        try await studioSnapshot(ContentView(model:m),width:1420,height:1010,url:dir.appendingPathComponent("00-input.jpg")) { host in
            guard let window = host.window, let canvas = m.timelineCanvas else { throw MCPToolError("Missing editor") }
            @MainActor func check(_ value:Bool,_ name:String) throws {
                TestRuntime.verify()
                try verifyStudio(value,name)
            }
            @MainActor func settle(_ ms:Int) async throws {
                try await Task.sleep(for:.milliseconds(ms))
                host.layoutSubtreeIfNeeded()
                TestRuntime.verify()
            }
            // Exercise the native field, a real ruler click and the normal
            // shortcut router. No activation or system-wide event injection.
            try await settle(420)
            guard let field = descendants(host,AssistantTextView.self).first,
                  let space = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],
                      timestamp:CACurrentMediaTime(),windowNumber:window.windowNumber,context:nil,
                      characters:" ",charactersIgnoringModifiers:" ",isARepeat:false,keyCode:49)
            else { throw MCPToolError("Missing composer") }
            try check(window.makeFirstResponder(field),"agent accepts an intentional click")
            field.insertText("next",replacementRange:field.selectedRange())
            try await settle(80)
            try check(!KeyCommands.route(space,m,in:window),"space belongs to focused agent input")
            field.keyDown(with:space)
            try await settle(80)
            try check(s.input == "next " && !m.isPlaying,"typing a space preserves the message")
            let point = canvas.convert(CGPoint(x:86,y:8),to:nil)
            for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:CACurrentMediaTime(),
                    windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:type == .leftMouseUp ? 0 : 1)
                else { throw MCPToolError("Missing mouse event") }
                if type == .leftMouseDown { canvas.mouseDown(with:event) } else { canvas.mouseUp(with:event) }
            }
            // Force a panel update after the click, just like a streaming response.
            s.input += "edit"
            try await settle(180)
            try check(window.firstResponder === canvas,"ruler click keeps focus after agent repaint")
            // Background fixture tabs defer building their player until activated.
            // Prime only the silent engine without activating a tab or window.
            guard TestRuntime.silent else { throw MCPToolError("Silent player required") }
            m.engine.rebuild(project:m.project,media:m.media,at:m.playhead)
            try check(!m.engine.isEmpty,"silent timeline ready")
            try check(KeyCommands.route(space,m,in:window),"editor handles space")
            try check(m.isPlaying,
                      "space plays after leaving the agent for the ruler")
            try check(KeyCommands.route(space,m,in:window) && !m.isPlaying && s.input == "next edit",
                      "second space pauses without typing in the agent")
            try check(window.makeFirstResponder(field),"composer can be refocused")
            guard let escape = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],
                      timestamp:CACurrentMediaTime(),windowNumber:window.windowNumber,context:nil,
                      characters:"\u{1B}",charactersIgnoringModifiers:"\u{1B}",isARepeat:false,keyCode:53)
            else { throw MCPToolError("Missing escape key") }
            field.keyDown(with:escape)
            try await settle(90)
            try check(window.firstResponder === canvas && s.input == "next edit","returning focus preserves unsent text")
        }
    }

    /// Offscreen exercise of the same pointer capture as a real card. Never
    /// post to the system event queue, request accessibility privileges or
    /// activate the user's window. Snapshot WebKit's remote layer separately.
    static func checkAgentWindow(_ url:URL,dir:URL) async throws {
        guard TestRuntime.background else { throw MCPToolError("Background only") }
        try checkAgentLane()
        try checkComposerSuggestion()
        try await checkComposerPlayback(url,dir:dir)
        let m = try await interviewFixture(url,transcript:agentTranscript)
        defer { m.stopInterviewPreview(); m.forgetSlot() }
        m.renameTimeline(m.book.current.slot,to:ui("访谈原版","Interview"))
        let s = m.interview, original = m.project, asset = original.assets[0].id
        let e = try m.interviewEvidence(scope:.timeline)
        let ids = ["c2","c5","c7"]
        let prompt = ui(agentPrompt,"Find the moments that directly praise Doubao Work.")
        try checkAgentHeader(m)
        m.showAgentPanel(true)
        let root = ContentView(model:m)
        try await studioSnapshot(root,width:1420,height:1010,url:dir.appendingPathComponent("00-welcome.jpg"),dragSurface:true) { host in
            guard let window = host.window, let canvas = m.timelineCanvas else { throw MCPToolError("Missing timeline") }
            TestRuntime.enableLocalDragEvents(window)
            var number = 0
            @MainActor func check(_ ok:Bool,_ name:String) throws {
                TestRuntime.verify()
                try verifyStudio(ok,name)
            }
            @MainActor func send(_ type:NSEvent.EventType,_ point:CGPoint) throws {
                number += 1
                guard let event = NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:CACurrentMediaTime(),
                    windowNumber:window.windowNumber,context:nil,eventNumber:number,clickCount:1,pressure:type == .leftMouseUp ? 0 : 1)
                else { throw MCPToolError("Event missing") }
                window.sendEvent(event)
            }
            @MainActor func settle(_ ms:Int = 220) async throws {
                try await Task.sleep(for:.milliseconds(ms))
                host.layoutSubtreeIfNeeded()
                TestRuntime.verify()
            }
            @MainActor func tap(_ p:CGPoint) async throws {
                try send(.leftMouseDown,p)
                try await settle(32)
                try send(.leftMouseUp,p)
                try await settle()
            }
            @MainActor func button(_ key:String) throws -> CGPoint {
                guard let r = MagicAnchors.rect(key), !r.isEmpty else { throw MCPToolError("Missing control \(key)") }
                log("AGENT control \(key) \(r)")
                return CGPoint(x:r.midX,y:r.midY)
            }
            @MainActor func card(_ index:Int) throws -> ContentDragHandle.Handle {
                guard let b = s.board,b.rows.indices.contains(index),
                      let h = descendants(host,ContentDragHandle.Handle.self).first(where:{ $0.origin == .agent(b.rows[index].id) })
                else { throw MCPToolError("Missing card \(index)") }
                return h
            }
            @MainActor func point(_ index:Int,action:String? = nil) throws -> CGPoint {
                let h = try card(index)
                if let action {
                    guard let r = h.actions[action] else { throw MCPToolError("No \(action) on row") }
                    return h.convert(CGPoint(x:r.midX,y:r.midY),to:nil)
                }
                return h.convert(CGPoint(x:h.bounds.width * 0.38,y:h.bounds.height * (s.pointer.table ? 0.5 : 0.64)),to:nil)
            }
            @MainActor func drag(_ from:CGPoint,_ to:CGPoint) async throws {
                try send(.leftMouseDown,from)
                let handlers = descendants(host,ContentDragHandle.Handle.self)
                let captured = handlers.filter(\.isTracking)
                if captured.count != 1 {
                    let actual = host.hitTest(host.convert(from,from:nil))
                    log("AGENT press \(from) captured=\(captured.count) hit=\(String(describing:actual.map { type(of:$0) }))")
                }
                try send(.leftMouseDragged,.init(x:from.x-5,y:from.y-7))
                try await settle(40)
                try send(.leftMouseDragged,to)
                try await settle(85)
            }
            @MainActor func shot(_ name:String) async throws {
                var page:WebFrame?
                if let web = descendants(host,AgentThread.Page.self).first {
                    let frame = WebFrame(frame:web.bounds)
                    frame.page = try await web.takeSnapshot(configuration:nil)
                    web.addSubview(frame)
                    page = frame
                }
                defer { page?.removeFromSuperview() }
                try studioFrame(host,dir.appendingPathComponent(name+".jpg"))
            }
            @MainActor func idle(after revision:Int) async throws {
                for _ in 0..<150 where s.busy || m.cutStamp.revision == revision {
                    if s.problem != nil { break }
                    try await settle(30)
                }
                try await settle(140)
                if let error = s.problem { throw MCPToolError(error) }
            }

            let notes = [ui("适合开场，直接评价理解能力。","A direct assessment makes a clear opener."),
                         ui("讲清使用场景。","Explains the use case."),
                         ui("用节省时间的体会收尾。","Close with the time saved.")]
            let quotes = try zip(ids,notes).map { id,note in
                let words = try e.candidate(id).words
                return try e.exactQuote(first:e.ids[words.lowerBound],last:e.ids[words.upperBound-1],reason:note)
            }
            try s.present(quotes,in:e,prompt:prompt)
            try await settle(650)
            try check(s.board?.rows.compactMap(\.reason) == notes && m.project == original,
                      "exact quotes retain ordered reasons inside the response")
            try await shot("00-reasons")
            s.reset()
            try await settle()
            try s.present(try ids.map(e.candidate),in:e,prompt:prompt)
            m.setView(pps:26,scrollX:0)
            try await settle(650)
            try await shot("01-stack")
            guard let web = descendants(host,AgentThread.Page.self).first else { throw MCPToolError("No bundled conversation") }
            let request = try await web.evaluateJavaScript("document.querySelector('.request')?.textContent") as? String
            try check(request == prompt && web.bounds.height > 20 && m.project == original,"local React dialogue displays the real user text")
            let first = try card(0)
            try check(first.actions.count == 2 && first.visibleRect.height > 36 && MagicAnchors.rect("agent.addAll") != nil,
                      "stack shows a source, audition and visible placement before listening")
            let owner = s.messageID
            let question = ui("这段素材讲了什么？","What's this clip about?")
            s.beginMessage(question,context:AgentTurnContext(m))
            let summary = ui("""
                受访者提到了**三个优点**。

                | 时间 | 内容 |
                |---|---|
                | 00:03 | **理解准确**，能听懂口语 |
                | 00:14 | **总结功能**，受访者最喜欢这一点 |
                | 00:23 | **节省时间**，减少重复工作 |
                ""","""
                The speaker mentions **three benefits**.

                | Time | Topic |
                |---|---|
                | 00:03 | **Accuracy** in spoken language |
                | 00:14 | **Summaries** are a favorite feature |
                | 00:23 | **Time saved** on repetitive tasks |
                """)
            s.answer(summary,to:question)
            try await settle(330)
            let inOrder = try await web.evaluateJavaScript("""
                (() => {
                    const [first,next] = document.querySelectorAll("article")
                    const slot = first?.querySelector(".delivery")
                    return !!slot && slot.clientHeight > 100 &&
                           slot.getBoundingClientRect().bottom <= next.getBoundingClientRect().top &&
                           !next.querySelector(".delivery") && document.querySelectorAll(".delivery").length === 1 &&
                           next.querySelectorAll(".markdown tbody tr").length === 3 &&
                           next.querySelectorAll(".markdown strong").length === 4
                })()
                """) as? Bool
            try check(inOrder == true && s.boardMessageID == owner && s.history.first?.delivery?.rows.count == 3,
                      "a follow-up keeps the clip stack inside its own response")
            try await shot("01-inline")
            let remaining = s.board?.order ?? []
            for id in remaining { s.removePick(id,on:m) }
            try await settle()
            let noCard = try await web.evaluateJavaScript("document.querySelectorAll('.delivery').length === 0") as? Bool
            try check(noCard == true && s.board == nil && s.history.first?.delivery == nil &&
                      s.reply == summary && m.project == original,"clearing an older list leaves the latest Markdown answer intact")
            s.reset()
            try await settle()
            try s.present(try ids.map(e.candidate),in:e,prompt:prompt)
            for _ in 0..<40 where s.pointer.list?.window !== window || s.pointer.list?.visibleRect.height ?? 0 < 20 {
                try await settle(50)
            }
            try await settle(200)
            try await tap(point(0))
            try check(s.pointer.expanded && m.project == original,"click the card itself to expand the stack")
            try check(try card(2).visibleRect.height > 1,"all three selects can be reached")
            s.pointer.hover = s.board?.order[1]
            try await settle()
            try await shot("02-cards")
            s.pointer.hover = nil
            try await tap(point(0,action:"source"))
            try check(abs(m.playhead - 3) < 0.04 && m.interviewMonitor == nil,"source tag seeks the source frame")
            try await tap(point(0,action:"play"))
            try check(m.interviewMonitor != nil && s.listening == s.board?.order.first && m.project == original,
                      "per-card audition works with the muted renderer")
            try await shot("02-listen")
            try await tap(point(0,action:"play"))
            try check(m.interviewMonitor == nil && m.project == original,"preview stops without applying")
            let before = s.items
            // Playback can replace SwiftUI's AppKit hosts. Resolve both rows
            // after it ends, using the same visible locations as the user.
            let above = try card(0).convert(NSPoint(x:30,y:7),to:nil)
            let origin = try point(1)
            try await drag(origin,above)
            if s.pointer.insertion != 0 || !canvas.ghosts.isEmpty {
                let active = try card(1)
                let boundary = s.pointer.boundary(s.board?.order ?? [],point:above,in:window)
                log("AGENT drag \(origin) to \(above) active=\(active.isTracking) boundary=\(boundary ?? -1) insertion=\(s.pointer.insertion ?? -1) ghosts=\(canvas.ghosts.count)")
                if let list = s.pointer.list {
                    log("AGENT list \(list.convert(list.visibleRect,to:nil)) bounds \(list.bounds) current \(list.window === window) pointer \(list.convert(above,from:nil))")
                } else { log("AGENT list missing") }
                for id in s.board?.order ?? [] {
                    let row = s.pointer.rowViews.object(forKey:id as NSUUID)
                    log("AGENT row \(String(describing:row?.convert(row?.bounds ?? .zero,to:nil))) current \(row?.window === window)")
                }
                try await shot("02-drag-fault")
            }
            try check(s.pointer.insertion == 0 && canvas.ghosts.isEmpty,"card drag finds variable height boundary")
            try await shot("02-reorder")
            try send(.leftMouseUp,above)
            try await settle()
            try check(s.items == [before[1],before[0],before[2]] && m.project == original,"card reorder is local")
            try await tap(button("agent.list"))
            try check(s.pointer.table,"table switch")
            try await shot("03-list")
            let last = try card(2)
            let end = last.convert(NSPoint(x:20,y:last.bounds.height-3),to:nil)
            try await drag(point(0),end)
            try check(s.pointer.insertion == 3,"table insertion line follows the pointer")
            try send(.leftMouseUp,end)
            try await settle()
            try check(s.items == [before[0],before[2],before[1]],"table and cards share one order")
            guard let v = canvas.magicWindowRect(of:original.clips[0],in:original) else { throw MCPToolError("No video lane") }
            let t = original.duration + 1.5
            m.setView(pps:26,scrollX:0)
            let drop = CGPoint(x:canvas.magicWindowX(t),y:v.midY)
            try check(canvas.bounds.contains(canvas.convert(drop,from:nil)),"test destination is inside the timeline")
            try await drag(point(1),drop)
            try check(canvas.ghosts.count == 2 && m.contentSession.dragFeedback.clip?.canDrop == true && m.project == original,
                      "dragging the text previews linked media before release")
            try await shot("04-drop-preview")
            try send(.leftMouseUp,drop)
            try await idle(after:e.stamp.revision)
            try check(m.project.clips.count == original.clips.count+2 && m.project.clips.contains {
                abs($0.sourceStart-23) < 0.001 && abs($0.start-t) < 0.04
            },"single drop commits the chosen row at the pointer")
            try await shot("04-single")
            let dropped = m.cutStamp.revision
            try await tap(button("agent.undo"))
            try await idle(after:dropped)
            try check(m.project == original && s.board?.evidence.stamp == m.cutStamp,"inline undo restores selection")
            let restored = m.cutStamp.revision
            try await tap(button("agent.addAll"))
            try await idle(after:restored)
            let placements = m.project.clips.filter { $0.kind == .video && $0.start >= original.duration }.sorted { $0.start < $1.start }
            try check(placements.map { Int($0.sourceStart.rounded()) } == [3,23,14] && m.book.timelines.count == 1,
                      "one click inserts all rows exactly once, preserving the shared order")
            try await shot("05-added")
            let inserted = m.cutStamp.revision
            try await tap(button("agent.undo"))
            try await idle(after:inserted)
            if m.project != original {
                log("AGENT undo mismatch \(m.project.clips.count), stamp \(m.cutStamp.revision), \(s.lastReceipt?.tool ?? "nil"), \(s.reply) \(s.problem ?? "")")
                try await shot("05-undo-fault")
            }
            try check(m.project == original, "one-click undo removes the full group and no other media")
            let src = try m.interviewEvidence(scope:.asset(asset))
            try s.present(try ids.map(src.candidate),in:src,prompt:prompt)
            try await settle()
            try await tap(point(1,action:"source"))
            try await settle()
            s.pointer.hover = s.board?.order[1]
            try await settle()
            log("AGENT source reached=\(m.browser.target?.id == asset) seek=\(m.browser.range.time) selection=\(m.mediaSelection == [asset]) err=\(s.problem ?? "")")
            try await shot("06-source")
            try check(m.browser.target?.id == asset && abs(m.browser.range.time-14)<0.04 && m.mediaSelection == [asset],
                      "source tag opens media browser without changing the timeline")
            s.pointer.hover = nil
            try s.present(src.candidates,in:src,prompt:prompt)
            s.pointer.table = false
            s.pointer.expanded = true
            try await settle(450)
            guard let list = s.pointer.list else { throw MCPToolError("Missing card stack") }
            let rect = list.convert(list.visibleRect,to:nil)
            try check(rect.height < list.bounds.height,"long list has a scrollable viewport")
            let low = CGPoint(x:rect.midX,y:rect.minY+8)
            try await drag(point(0),low)
            for _ in 0..<60 where s.pointer.insertion != src.candidates.count { try await settle(50) }
            log("AGENT autoscroll initial=\(rect) final=\(list.convert(list.visibleRect,to:nil)) boundary=\(s.pointer.insertion ?? -1)")
            try check(s.pointer.insertion == src.candidates.count,"dragging near the lower edge scrolls to the last clip")
            try send(.leftMouseUp,low)
            try await settle()
            try check(s.items == Array(src.candidates.dropFirst()) + [src.candidates[0]] && m.project == original,
                      "reorder past the initial viewport keeps the timeline unchanged")
            try check(window.contentView?.bounds.contains(button("agent.addAll")) == true,"placement remains visible after scrolling")

            s.reset()
            m.leaveSource()
            m.jumpContent(to:12.5)
            let event = ui("访谈原片","Interviews")
            m.saveEvent(event,members:[asset])
            m.saveEvent(ui("补拍镜头","B-roll"),includeSelection:false)
            m.filterEvent(.all)
            try await settle()
            guard let editor = descendants(host,AssistantTextView.self).first,let picker = editor.mentions else {
                throw MCPToolError("Missing composer")
            }
            try await tap(button("agent.mention"))
            try await settle()
            try await shot("08-mentions")
            try check(picker.query == "" && picker.rows.map(\.track) == ["V1","A1"],"@ button opens an in-panel timeline picker")
            let cursor = m.playhead, entered = m.mediaSelection, revision = m.cutStamp
            let previewRow = picker.rows[0]
            picker.preview(previewRow,at:0.35)
            try await settle(700)
            try check(picker.hovered?.id == previewRow.id && picker.decodedTime != nil && cursor == m.playhead &&
                      m.interviewMonitor == nil && entered == m.mediaSelection && m.cutStamp == revision,
                      "hover decodes the source in place without stealing the playhead or starting an audition")
            try await shot("08-preview")
            picker.preview(previewRow,at:0.81)
            try await settle(450)
            try check((picker.decodedTime ?? 0) > previewRow.previewTime(0.7),"scrubbing the reference changes the decoded frame")
            picker.endPreview(previewRow.id)
            try await tap(button("agent.mention."+event))
            try await settle()
            try check(picker.rows.first?.id == .asset(asset) && picker.rows.count == 1,"event lists its own media")
            try await shot("09-event")
            try await tap(button("agent.mention.row.0"))
            let pool = try AgentTurnContext.bound(s.input,in:s.boundReferences)
            try check(picker.query == nil && pool.first?.id == .asset(asset) && cursor == m.playhead &&
                      m.mediaSelection == entered && revision == m.cutStamp,"selecting @ media keeps cursor, selection and project intact")
            editor.deleteBackward(nil)
            try await settle()
            try check(s.input.isEmpty,"delete removes a complete @ mention")
            editor.insertText(ui("只查@","Find @"),replacementRange:editor.selectedRange())
            try await settle()
            try check(picker.query == "" && picker.rows.count == 2,"typing @ after native text opens the picker")
            @MainActor func key(_ code:UInt16) throws {
                guard let action = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:CACurrentMediaTime(),
                                windowNumber:window.windowNumber,context:nil,characters:"",charactersIgnoringModifiers:"",
                                isARepeat:false,keyCode:code) else { throw MCPToolError("no event") }
                editor.keyDown(with:action)
            }
            try key(125)
            try key(36)
            try await settle()
            let chosen = try AgentTurnContext.bound(s.input,in:s.boundReferences)
            try check(chosen.first?.track == "A1" && s.history.isEmpty && !s.busy,"Down and Return bind the audio occurrence without sending")
            try await shot("10-referenced")
            editor.insertText("@z",replacementRange:editor.selectedRange())
            try await settle()
            try key(53)
            try await settle()
            try check(picker.query == nil && !s.busy && s.input.contains("@z"),"Escape dismisses the picker without sending")
            guard let ref = pool.first else { throw AgentReference.stale }
            let promptWithReference = ui("把 \(ref.token) 插到播放头","Insert \(ref.token) at the playhead")
            editor.insertText(promptWithReference,replacementRange:NSRange(location:0,length:(editor.string as NSString).length))
            try await settle()
            try check(picker.query == nil && s.input == promptWithReference &&
                      AgentReferenceInsert.requested(AgentTurnContext(m,references:[ref]).instruction(s.input)),
                      "an existing @ token still binds after editing the sentence")
            let peer = try wholeReferenceClient(in:dir)
            defer { try? FileManager.default.removeItem(at:peer);s.offlineTestPeer = nil }
            s.offlineTestPeer = peer
            try key(36)
            for _ in 0..<40 where s.referenceInsert == nil { try await settle(100) }
            try check(s.referenceInsert?.edit.start == 12.5 && m.project == original && s.dialog.launches == 1 &&
                      s.lastTools == ["get_context","prepare_edit"],
                      "Return sends bound reference to isolated peer and previews the frozen playhead without editing")
            try await shot("10-insert")
            let revisionBefore = m.cutStamp.revision
            try await tap(button("agent.insertReference"))
            try await idle(after:revisionBefore)
            try check(s.referenceInsert == nil && abs(m.project.duration-original.duration*2)<0.04 &&
                      m.undoableCut != nil,"one click inserts the named whole clip at the frozen playhead")
            try await s.submit("undo",on:m)
            try check(m.project == original,"undo reverts the exact inserted reference")
            s.reset()
            m.filterEvent(.all)
            let current = try m.interviewEvidence(scope:.timeline)
            try s.present(try ids.map(current.candidate),in:current,prompt:prompt)
            try await s.submit(ui("全部加入时间线","Append all to the timeline"),on:m)
            guard let added = s.board, s.placed != nil else { throw AgentBoard.stale }
            m.jumpContent(to:12.5)
            s.beginMessage(ui("调一下这三段的气口，移到播放头。","Tidy the pauses and move those three clips to the playhead."),
                           context:AgentTurnContext(m))
            try s.stage(.init(at:12.5,breaths:true),ordered:added.rows.reversed().map(\.candidate),list:added,on:m)
            try await settle(580)
            try await shot("11-follow-up")
            guard let dialogue = descendants(host,AgentThread.Page.self).first else { throw AgentBoard.stale }
            let articles = try await dialogue.evaluateJavaScript("document.querySelectorAll('article').length") as? Int
            let clock = try await dialogue.evaluateJavaScript("document.querySelector('article:last-child time')?.textContent") as? String
            try check(articles == 3 && clock == s.messageTime,"recent dialogue and the frozen playhead remain visible together")
            let counts = try await dialogue.evaluateJavaScript("Array.from(document.querySelectorAll('article'),a=>a.querySelectorAll('.delivery').length)") as? [Int]
            try check(counts == [1,0,1] && s.history.first?.delivery?.rows.map(\.id) == added.order &&
                      s.board?.order == Array(added.order.reversed()),"a changed list is a new delivery, not a mutation of the first answer")
            let start = m.cutStamp.revision
            try await tap(button("agent.confirmPosition"))
            try await idle(after:start)
            try check(s.arrangement == nil && s.placedStart == 12.5 && abs(m.project.duration - original.duration - (s.board?.seconds ?? 0)) < 0.04,
                      "visible target button moves the list without duplicating the append")

            // A previous answer is reusable media, even if the user has since
            // edited the target. Exercise real pointer capture, not just a method.
            s.reset()
            m.mutate { $0 = original }
            m.leaveSource()
            let raw = try m.interviewEvidence(scope:.asset(asset))
            try s.present([try raw.candidate("c5")],in:raw,prompt:prompt)
            guard let owner = s.boardMessageID, let row = s.board?.rows.first else { throw AgentBoard.stale }
            @MainActor func dropOnce(_ start:CGPoint,_ time:Double,_ name:String) async throws {
                let revision = m.cutStamp.revision, old = m.project.clips.count
                let to = CGPoint(x:canvas.magicWindowX(time),y:v.midY)
                try await drag(start,to)
                try check(canvas.ghosts.count == 2 && m.contentSession.dragFeedback.clip?.canDrop == true,
                          name+" linked A/V preview")
                try send(.leftMouseUp,to)
                try await idle(after:revision)
                let added = m.project.clips.suffix(2)
                try check(m.project.clips.count == old+2 && added.allSatisfy {
                    $0.assetID == asset && abs($0.sourceStart - 14) < 0.04
                } && added.contains(where:{ addedClip in m.captionBlocks.contains(where:{ $0.clipID == addedClip.id }) }),
                          name+" uses the original frames with captions")
            }
            m.setView(pps:20,scrollX:0)
            try await settle(490)
            try await dropOnce(point(0),original.duration+1,"first agent drop")
            try await shot("12-reusable")
            try await dropOnce(point(0),m.project.duration+0.5,"dragging the same card again")
            m.mutate { $0.clips = []; $0.captions = nil }
            m.setView(pps:24,scrollX:0)
            try await settle(420)
            try await dropOnce(point(0),1,"after clearing the timeline")
            let placed = m.project
            try check((try? s.dragParts([row.id],on:m)) == nil,"automatic stale commands remain blocked")
            s.beginMessage("Next",context:AgentTurnContext(m))
            let newer = try m.interviewEvidence(scope:.asset(asset))
            try s.present([try newer.candidate("c2")],in:newer,prompt:prompt)
            let latest = s.board?.id, reply = s.reply
            try await settle(650)
            guard let previous = descendants(host,ContentDragHandle.Handle.self).first(where:{
                $0.origin == .delivery(owner,row.id)
            }) else { throw MCPToolError("Missing historical drag handle") }
            let from = previous.convert(NSPoint(x:previous.bounds.midX,y:previous.bounds.midY),to:nil)
            try await shot("13-history")
            try await dropOnce(from,m.project.duration+0.4,"historical answer after a follow-up")
            try check(s.board?.id == latest && reply == s.reply && s.canUndoCopy(owner,on:m),
                      "dragging history preserves the current answer and owns its own undo")
            let priorUndo = m.cutStamp.revision
            s.undoPlacement(on:m,delivery:owner)
            try await idle(after:priorUndo)
            try check(m.project == placed,"undo removes exactly the repeated insert")
        }
        try await checkNativeAgentProgress(m,dir:dir)
        try await checkAgentProgress(dir)
    }

    private static func checkAgentHeader(_ model:EditorModel) throws {
        guard let asset = model.project.assets.first else { throw MCPToolError("Missing source fixture") }
        let session = model.interview
        let panel = InterviewPanel(model:model,session:session,compact:true,narrow:true)
        let previousSelection = model.mediaSelection
        let previousInput = session.input
        defer { model.mediaSelection = previousSelection; session.input = previousInput }
        model.mediaSelection = [asset.id]
        try verifyStudio(panel.contextClue == ui("线索 · \(asset.name)","Clue · \(asset.name)"),
                         "a media click supplies a secondary clue")
        let ref = AgentReference(asset)
        session.bind(ref)
        session.input = ref.token
        try verifyStudio(panel.contextClue == "@ " + ref.name,
                         "an unsent @ mention takes visual precedence over the ordinary selection")
    }

    private static func checkNativeAgentProgress(_ model:EditorModel,dir:URL) async throws {
        let progress = AssistantProgress(model:model,session:model.interview,translation:model.translation)
        let active = model.captionRecognitionActive
        let message = model.captionRecognitionMessage
        defer { model.captionRecognitionActive = active; model.captionRecognitionMessage = message }
        model.captionRecognitionActive = true
        model.captionRecognitionMessage = ui("正在读取字幕","Reading captions")
        try verifyStudio(progress.phase == model.captionRecognitionMessage,"native status uses the current caption operation")
        let output = dir.appendingPathComponent("07-native-progress.jpg")
        try await studioSnapshot(progress.background(Theme.panel),width:320,height:38,url:output) { host in
            model.captionRecognitionMessage = ui("正在核对原话","Checking quotes")
            try await Task.sleep(for:.milliseconds(100))
            try verifyStudio(progress.phase == model.captionRecognitionMessage,"native status advances with the operation")
            try studioFrame(host,output)
        }
    }

    /// Only used by the opt-in CLI test, with the same synthetic eight-line
    /// transcript as the picks fixture. Exercise both sides of the inline layout.
    static func checkLiveSummary(_ m:EditorModel,dir:URL) async throws {
        let output = dir.appendingPathComponent("live-summary.jpg")
        let panel = InterviewPanel(model:m,session:m.interview,compact:false)
        try await studioSnapshot(panel,width:398,height:928,url:output) { host in
            guard let web = descendants(host,AgentThread.Page.self).first else { throw MCPToolError("No conversation page") }
            var matches = false
            for _ in 0..<60 {
                host.layoutSubtreeIfNeeded()
                let ready = try await web.evaluateJavaScript("""
                    (() => {
                      const [selection, summary] = document.querySelectorAll("article")
                      const slot = selection?.querySelector(".delivery")
                      return !!slot && !!summary && slot.clientHeight > 100 &&
                        slot.getBoundingClientRect().bottom <= summary.getBoundingClientRect().top &&
                        !summary.querySelector(".delivery") &&
                        summary.querySelectorAll("table tbody tr").length === 3 &&
                        summary.querySelectorAll("table th").length === 2
                    })()
                    """) as? Bool
                if ready == true, let list = m.interview.pointer.list, list.window === host.window, list.visibleRect.height > 30 {
                    matches = true
                    break
                }
                try await Task.sleep(for:.milliseconds(50))
            }
            try verifyStudio(matches,"the live Markdown table renders below the original native clip list")
            let overlay = WebFrame(frame:web.bounds)
            overlay.page = try await web.takeSnapshot(configuration:nil)
            web.addSubview(overlay)
            defer { overlay.removeFromSuperview() }
            try studioFrame(host,output)
            TestRuntime.verify()
        }
    }

    private static func checkAgentProgress(_ dir:URL) async throws {
        let label = ui("正在整理片段顺序","Ordering clips")
        let prompt = ui(agentPrompt,"Find the moments that directly praise Doubao Work.")
        let thread = AgentThread(messages:[
                .init(id:UUID(),request:prompt,reply:"")
            ],phase:label,height:.constant(114),failed:.constant(false))
            .padding(14).background(Theme.panel)
        let picture = dir.appendingPathComponent("07-thinking.jpg")
        try await studioSnapshot(thread,width:320,height:142,url:picture) { host in
            guard let web = descendants(host,AgentThread.Page.self).first else { throw MCPToolError("Missing Agent thread") }
            let query = "document.querySelector('.ui-tlc__label:not(.ui-tlc__label--out)')?.textContent ?? ''"
            var current = ""
            for _ in 0..<40 {
                current = (try? await web.evaluateJavaScript(query)) as? String ?? ""
                if current == label { break }
                try await Task.sleep(for:.milliseconds(50))
            }
            try verifyStudio(current == label,"bundled AffectUI follows the supplied phase in a narrow panel")
            try await Task.sleep(for:.milliseconds(300))
            let fitted = try await web.evaluateJavaScript("""
                (() => {
                    const label = document.querySelector('.ui-tlc__label:not(.ui-tlc__label--out)')
                    return label.clientWidth >= label.scrollWidth && label.parentElement.clientWidth >= label.scrollWidth
                })()
                """) as? Bool
            try verifyStudio(fitted == true,"short progress label is fully visible")
            let overlay = WebFrame(frame:web.bounds)
            overlay.page = try await web.takeSnapshot(configuration:nil)
            web.addSubview(overlay)
            try studioFrame(host,picture)
            overlay.removeFromSuperview()
            let request = "<b>Only text</b> & \"visible\""
            let data:[String:Any] = ["messages":[["id":"sample","request":request,"reply":"OK"]],
                                     "step":"","colors":[String:String](),"reduce":true,"language":"en"]
            try await evaluateFixture(web,"window.renderConversation(state)",["state":data])
            try await Task.sleep(for:.milliseconds(250))
            let safe = try await web.evaluateJavaScript("""
                document.querySelector('#dialog[data-reduce] .request')?.textContent === '<b>Only text</b> & "visible"' &&
                !document.querySelector('article b, .ui-tlc') && document.querySelector('.response')?.textContent === 'OK'
                """) as? Bool
            try verifyStudio(safe == true,"response dismisses loader, respects reduced motion and keeps quoted markup as text")
            let reply = """
            这段素材约 **7分56秒**，主要有五部分。

            | 时间 | 内容 |
            |---|---|
            | 00:15–01:59 | **产品推荐**：飞书生态、连接器优势，降低企业 AI 使用门槛。 |
            | 02:16–03:34 | **提示词使用经验**：日常使用只需简单的口语化指令。 |

            **核心观点：豆包工作适用于真实的企业办公场景。
            **
            """
            var updated = data
            updated["messages"] = [["id":"sample","request":"@【camera】 讲了什么？","reply":reply]]
            try await evaluateFixture(web,"window.renderConversation(state)",["state":updated])
            try await Task.sleep(for:.milliseconds(200))
            let markdown = try await web.evaluateJavaScript("""
                document.querySelectorAll(".response tbody tr").length === 2 &&
                document.querySelectorAll(".response strong").length === 4 &&
                !document.querySelector(".response").textContent.includes("**") &&
                document.querySelector(".mention") && document.body.scrollWidth <= innerWidth
                """) as? Bool
            try verifyStudio(markdown == true,"narrow Markdown reply renders table, strong and mention without horizontal overflow")
            updated["messages"] = [["id":"sample","request":"test","reply":"<img src=x onerror=alert(1)> ![x](https://example.org/a) [x](javascript:alert(1))\n\n- **safe**\n- \u{60}code\u{60}"]]
            try await evaluateFixture(web,"window.renderConversation(state)",["state":updated])
            try await Task.sleep(for:.milliseconds(150))
            let inert = try await web.evaluateJavaScript("""
                !document.querySelector(".response img,.response a,.response script") &&
                document.querySelectorAll(".response li").length === 2 &&
                document.querySelector(".response code")?.textContent === "code"
                """) as? Bool
            try verifyStudio(inert == true,"Markdown never loads remote images or treats user text as executable markup")
            TestRuntime.verify()
        }
    }
}
