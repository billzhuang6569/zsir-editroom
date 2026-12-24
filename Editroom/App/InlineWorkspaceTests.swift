import AppKit
import SwiftUI
import WebKit

extension SelfTest {
    static let sourceExample = Transcript(words:[
        .init(start:0.40,end:0.86,text:"这次"),
        .init(start:0.86,end:1.43,text:"体验"),
        .init(start:1.43,end:1.94,text:"豆包"),
        .init(start:1.94,end:2.6,text:"工作。"),
        .init(start:4.1,end:4.6,text:"效率"),
        .init(start:4.6,end:5.2,text:"提高了。"),
        .init(start:7.0,end:8.5,text:"写一份新提案。")
    ],language:"zh")

    static func checkInlineWorkspace(_ url:URL,dir:URL) async throws {
        guard TestRuntime.background,TestRuntime.silent else { throw MCPToolError("Requires silent self-test") }
        let file = Transcripts.folder.appendingPathComponent(ReverseAudio.cacheName(for:url)+".json")
        guard !FileManager.default.fileExists(atPath:file.path) else { throw MCPToolError("Use a disposable movie") }
        Transcripts.shared.install(sourceExample,for:url)
        defer { Transcripts.shared.forget(url);try? FileManager.default.removeItem(at:file) }
        try await checkSourceSharing(url,dir:dir)
        try await checkInlineTimeline(url,dir:dir)
        if CommandLine.arguments.contains("--live-views61") { try await checkLiveViews(url,dir:dir) }
        TestRuntime.verify()
        log("INLINE WORKSPACE PASS")
    }

    static func checkSourceSharing(_ url:URL,dir:URL) async throws {
        try verifyStudio(SourceCaptions.mergedText(base:"我们去上海",source:"大家去上海",edit:"我们去杭州") == "大家去杭州" &&
                         SourceCaptions.mergedText(base:"豆包",source:"抖音",edit:"飞书") == nil &&
                         SourceCaptions.mergedText(base:"甲乙丙丁戊",source:"甲一丁戊",edit:"甲乙二戊") == nil,
                         "separate changes inside one ASR token combine, ambiguous overlap is protected")
        let m = try await interviewFixture(url,transcript:sourceExample)
        defer { m.leaveSource();m.forgetSlot() }
        let asset = m.project.assets[0],id = asset.id
        m.mutate { $0.clips = []; $0.captions = nil }
        let project = m.project
        let doc = m.contentDocument(id)
        m.contentSession.load(doc,select:ContentSelection(doc,0..<2))
        m.editContentCaption()
        try verifyStudio(m.project == project && m.captionInspectorSourceID == id && m.captionEditRequest != nil &&
                         m.project.captions == nil,"source pencil works without a timeline caption track")
        m.captionEditRequest = nil
        let rows = m.inspectorRows(id)
        guard let original = rows.first(where:{ $0.text.contains("豆包") }) else { throw MCPToolError("source cue") }
        let new = original.text.replacingOccurrences(of:"豆包",with:"抖音")
        try verifyStudio(m.updateSourceCaptions(id,rows:[original]) { $0.setCaptionText(original,to:new) },
                          "source-only spelling edit")
        try verifyStudio(m.contentDocument(id).words.map(\.text).joined().contains("抖音") &&
                         m.contentTranscript(asset)?.words == sourceExample.words && m.project.clips.isEmpty,
                         "one corrected manuscript and immutable recognition evidence")
        try verifyStudio(!m.updateSourceCaptions(id,rows:[original]) { $0.setCaptionText(original,to:"stale") },
                         "late focus change cannot overwrite a newer line")
        let preserved = m.project
        let beforeSplit = m.contentDocument(id)
        guard let corrected = m.inspectorRows(id).first else { throw MCPToolError("missing source for split") }
        let inside = m.splitSourceCaption(id,block:corrected,value:corrected.text,caret:3)
        let afterSplit = m.contentDocument(id)
        try verifyStudio(inside != nil && m.inspectorRows(id).prefix(2).map(\.text) == ["这次体","验抖音工作"] &&
                         beforeSplit.words == afterSplit.words,
                         "a manual break inside a word preserves the manuscript, every time and style anchor")
        m.undo()
        try verifyStudio(m.project == preserved,"undo estimated break restores source cue")
        m.restoreSourceTranscript(id)
        try verifyStudio(m.inspectorRows(id).first?.text == original.text,"source reset restores the recognition baseline")
        m.undo()
        try verifyStudio(m.project == preserved,"reset is undoable")
        m.showTimelineCaptions()
        var batch = m.project
        batch.clips = batch.audioTracks.prefix(2).map { t in Clip(trackID:t.id,kind:.audio,assetID:id,start:0,duration:6) }
        let ids = Set(batch.clips.map(\.id))
        try verifyStudio(ids.count == 2 && m.composeSourceCaptions(in:&batch,ids:ids) == 0 && batch.captions == nil &&
                         batch.clips.allSatisfy { $0.captionSheet == nil },"no arbitrary voice from simultaneous source placements")
        batch.audioTracks[1].muted = true
        try verifyStudio(m.composeSourceCaptions(in:&batch,ids:ids) == 1 && batch.clips[0].captioned == true &&
                         batch.clips[1].captioned != true,"backfill follows audible tracks only")
        for position in [0.0,7.0] {
            guard let payload = m.markedPayload(id:id,from:0,until:6) else { throw MCPToolError("source placement") }
            m.insert(m.makeClips(payload,at:position,videoTrack:m.project.videoTracks[0].id,audioTrack:m.project.audioTracks[0].id))
        }
        let base = m.project
        let occurrences = m.captionBlocks.filter { $0.text.contains("抖音") }
        log("SOURCE placements \(m.captionBlocks.map { "\($0.start) \($0.text)" }) differences=\(m.sourceDifferences.count)")
        try verifyStudio(occurrences.count == 2 && abs(occurrences[1].start-7.4)<0.001 &&
                         m.sourceDifferences.isEmpty && !m.captionBlocks.contains { $0.text.contains("提案") },
                         "new I/O placements inherit corrected cues on their own clocks")
        m.mutate { p in
            for i in p.clips.indices where p.clips[i].start < 1 {
                p.clips[i].sourceStart = 0.86
                p.clips[i].duration = 1.08
            }
        }
        if let middle = m.captionBlocks.first {
            try verifyStudio(middle.text == "体验抖音","trimmed middle only shows audible words")
            m.setCaptionText(middle,to:"体验飞书")
            try verifyStudio(m.inspectorRows(id).first?.text == "这次体验飞书工作" &&
                             m.captionBlocks.first?.text == "体验飞书","editing a trim preserves both hidden ends")
            m.undo()
        } else { throw MCPToolError("Empty trimmed cue") }
        m.undo()
        let firstBreak = m.splitCaption(occurrences[0],value:occurrences[0].text,caret:4)
        try verifyStudio(firstBreak != nil && m.captionBlocks.prefix(2).map(\.text) == ["这次体验","抖音工作"] &&
                         m.sourceDifferences.isEmpty && m.inspectorRows(id).first?.text == occurrences[0].text &&
                         m.captionBlocks.contains { $0.id == occurrences[1].id && $0.text == occurrences[1].text },
                         "timeline break is local to one occurrence")
        m.undo()
        try verifyStudio(m.project == base && m.sourceDifferences.isEmpty,"undo a layout edit in both views")
        m.duplicateCaptionTrack()
        guard let independent = m.captionBlocks.first, independent.trackID != occurrences[0].trackID else {
            throw MCPToolError("Missing independent track")
        }
        m.setCaptionText(independent,to:"Independent")
        try verifyStudio(m.captionBlocks.first?.text == "Independent" && m.inspectorRows(id).first?.text == occurrences[0].text &&
                         m.project.sourceCaptions == base.sourceCaptions && m.sourceDifferences.isEmpty,
                         "an independent track is private to this edit")
        m.undo()
        m.undo()
        if let track = occurrences[0].trackID { m.selectCaptionTrack(track) }
        try verifyStudio(m.project == base,"undo independent text and track")
        let edited = occurrences[0].text.replacingOccurrences(of:"抖音",with:"飞书")
        m.setCaptionText(occurrences[0],to:edited)
        try verifyStudio(m.inspectorRows(id).first?.text == edited && m.captionBlocks.contains { $0.text.contains("抖音") } &&
                         m.contentDocument(id).words.map(\.text).joined().contains("飞书") &&
                         m.sourceDifferences.count == 1 && m.sourceDifferences.first?.clip == occurrences[1].clipID,
                         "timeline correction reaches source, sibling only gets a diff")
        let changed = m.project
        m.undo()
        try verifyStudio(m.project == base && m.sourceDifferences.isEmpty,"one undo restores timeline and source together")
        m.redo()
        try verifyStudio(m.project == changed && m.sourceDifferences.count == 1,"redo restores the pending comparison")
        // An older cut can still be edited while an update is pending.
        // Do not silently revert the source correction when a different word is fixed.
        let oldRow = occurrences[1]
        m.setCaptionText(oldRow,to:oldRow.text.replacingOccurrences(of:"这次",with:"首次"))
        try verifyStudio(m.inspectorRows(id).first?.text == "首次体验飞书工作" &&
                         m.captionBlocks.contains { $0.text == "首次体验抖音工作" } &&
                         m.sourceDifferences.count == 2,
                         "pending source spelling survives a separate timeline correction")
        m.undo()
        try verifyStudio(m.project == changed,"undo restores the pending revision, including its sibling")
        let sibling = m.sourceDifferences[0]
        try verifyStudio(m.applySourceUpdates(sibling) == 1 && m.sourceDifferences.isEmpty &&
                         m.captionBlocks.filter { $0.text == edited }.count == 2,"one occurrence accepts source change")
        try verifyStudio(m.applySourceUpdates(sibling) == 0,"stale review cannot apply twice")
        m.undo()
        let beforeSource = m.project
        guard let line = m.inspectorRows(id).first else { throw MCPToolError("source missing") }
        let mark = m.contentDocument(id).words.map(\.paragraph)
        let caret = max(1,line.text.count/2)
        try verifyStudio(m.splitSourceCaption(id,block:line,value:line.text,caret:caret) != nil &&
                         m.contentDocument(id).words.map(\.paragraph) == mark && m.project.clips == beforeSource.clips &&
                         m.sourceDifferences.count == 2,"source line break leaves paragraphs and existing cuts intact")
        let spelling = CaptionInlineDiff("我觉得窦包工作","我觉得豆包工作")
        let split = CaptionInlineDiff("这次体验飞书工作","这次体验\n飞书工作")
        let joined = CaptionInlineDiff("Hello\nworld","Hello world")
        try verifyStudio(spelling.runs.filter { $0.kind != .same }.map(\.visible) == ["窦","豆"] &&
                         split.runs.map(\.visible).joined() == "这次体验↵飞书工作" &&
                         joined.runs.filter { $0.kind != .same }.map(\.visible) == ["↵","·"],
                         "compact review marks changed graphemes and line breaks inline")
        let pending = m.project
        try verifyStudio(m.sourceDifferences.allSatisfy { !$0.conflict },
                         "an inherited spelling correction is not a divergent local edit")
        m.setCaptionText(occurrences[0],to:edited.replacingOccurrences(of:"工作",with:"助手"))
        try verifyStudio(m.inspectorRows(id).count == pending.sourceCaptions?[id]?.cues.count &&
                         m.inspectorRows(id).map(\.text).joined().contains("飞书助手") && m.sourceDifferences.count == 2,
                         "an old unsplit occurrence cannot undo a newer source break")
        m.undo()
        try verifyStudio(m.project == pending,"undo keeps the earlier manual split")
        let saved = try JSONEncoder().encode(SavedDocument(project:pending,library:m.book,edits:m.edits))
        let decoded = try JSONDecoder().decode(SavedDocument.self,from:saved)
        try verifyStudio(decoded.project == pending,"source, original evidence and pending timeline survive file round trip")
        m.showTimelineCaptions()
        m.setView(pps:60,scrollX:0)
        m.seek(to:0.8)
        try await studioSnapshot(ContentView(model:m),width:1440,height:940,url:dir.appendingPathComponent("source-changes.jpg"),dragSurface:true) { host in
            guard let window = host.window,let canvas = m.timelineCanvas else { throw MCPToolError("No test window") }
            TestRuntime.enableLocalDragEvents(window)
            @MainActor func tapUpdate(_ key:String) async throws {
                guard let r = MagicAnchors.rect(key), !r.isEmpty else { throw MCPToolError("Missing \(key)") }
                let p = CGPoint(x:r.midX,y:r.midY)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard let event = NSEvent.mouseEvent(with:type,location:p,modifierFlags:[],timestamp:CACurrentMediaTime(),
                        windowNumber:window.windowNumber,context:nil,eventNumber:2,clickCount:1,pressure:type == .leftMouseUp ? 0 : 1)
                    else { throw MCPToolError("Missing update click") }
                    window.sendEvent(event)
                    try await Task.sleep(for:.milliseconds(type == .leftMouseUp ? 180 : 40))
                }
                host.layoutSubtreeIfNeeded()
                TestRuntime.verify()
            }
            m.setView(pps:60,scrollX:0)
            try await Task.sleep(for:.milliseconds(380))
            guard let cell = descendants(host,CaptionNativeCell.self).first(where:{ $0.hasSourceUpdate }),
                  let rect = canvas.captionRect(occurrences[0]) else { throw MCPToolError("Missing source update outline") }
            let point = canvas.convert(CGPoint(x:rect.midX,y:rect.midY),to:nil)
            guard let move = NSEvent.mouseEvent(with:.mouseMoved,location:point,modifierFlags:[],timestamp:CACurrentMediaTime(),
                                               windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:0,pressure:0)
            else { throw MCPToolError("Missing motion") }
            canvas.mouseMoved(with:move)
            try await Task.sleep(for:.milliseconds(360))
            try verifyStudio(!descendants(host,NSHostingView<SourceCaptionHover>.self).isEmpty &&
                             cell.status.toolTip?.contains("飞书") == true,"hover shows both texts and cell offers update")
            guard let hint = descendants(host,NSHostingView<SourceCaptionHover>.self).first else { throw MCPToolError("No diff") }
            log("Caption viewport: cell \(cell.bounds) visible \(cell.visibleRect), action \(cell.status.visibleRect)")
            try verifyStudio(cell.status.visibleRect.intersection(cell.status.bounds).width >= 24,"the entire review action fits beside a permanent scroller")
            try verifyStudio(hint.frame.width <= 240 && hint.frame.height <= 80 &&
                             cell.text.font?.pointSize == WorkspaceTokens.TypeSize.support &&
                             cell.time.font?.pointSize == WorkspaceTokens.TypeSize.micro &&
                             cell.frame.height <= 36 && cell.status.frame.height >= 24,
                             "compact caption row and hover keep full-size hit targets")
            log("Caption geometry: row \(cell.frame.height) hover \(hint.frame.size)")
            try studioFrame(host,dir.appendingPathComponent("source-hover.jpg"))
            try await tapUpdate("captions.updateOne")
            try verifyStudio(m.sourceDifferences.count == 1 && m.sourceDifferences[0].clip == occurrences[1].clipID,
                             "pointer on the hover icon updates only its own occurrence")
            m.undo()
            try await Task.sleep(for:.milliseconds(180))
            guard let reset = descendants(host,CaptionNativeCell.self).first(where:{ $0.hasSourceUpdate }) else {
                throw MCPToolError("Missing source update row after undo")
            }
            reset.status.performClick(nil)
            try await Task.sleep(for:.milliseconds(100))
            try verifyStudio(m.sourceDifferences.count == 1,"native update icon accepts just one occurrence")
            m.undo()
            try await Task.sleep(for:.milliseconds(180))
            canvas.mouseMoved(with:move)
            try await Task.sleep(for:.milliseconds(360))
            if let second = canvas.captionRect(occurrences[1]),
               let event = NSEvent.mouseEvent(with:.mouseMoved,location:canvas.convert(CGPoint(x:second.midX,y:second.midY),to:nil),
                   modifierFlags:[],timestamp:CACurrentMediaTime(),windowNumber:window.windowNumber,
                   context:nil,eventNumber:2,clickCount:0,pressure:0) {
                canvas.mouseMoved(with:event)
                try await Task.sleep(for:.milliseconds(360))
                try studioFrame(host,dir.appendingPathComponent("source-word-diff.jpg"))
            }
            try await tapUpdate("captions.updateAll")
            try verifyStudio(m.sourceDifferences.isEmpty && m.project != pending,"pointer on update all applies both changes")
            m.undo()
        }
        try verifyStudio(m.project == pending && m.applySourceUpdates() == 2 && m.sourceDifferences.isEmpty,
                         "update all accepts both split groups as one edit")
        m.undo()
        try verifyStudio(m.project == pending,"batch update reverts in one undo")
        m.mutate { $0.captions?.frozen = true }
        try verifyStudio(m.sourceDifferences.allSatisfy(\.locked) && m.applySourceUpdates() == 0,"locked timeline remains untouched")
        m.undo()
        let first = m.book.current.slot
        m.addTimeline()
        try verifyStudio(m.project.sourceCaptions == pending.sourceCaptions && m.project.clips.isEmpty,
                         "sibling timelines share library speech, not individual cuts")
        _ = m.replaceCaptionText("飞书",with:"协作",source:id)
        m.switchTimeline(first)
        try verifyStudio(m.inspectorRows(id).map(\.text).joined().contains("协作") && m.project.clips == pending.clips,
                         "parked timeline retains old words until acceptance")
        m.undo()
        try verifyStudio(m.inspectorRows(id).map(\.text).joined().contains("协作"),"local undo never overwrites a sibling's newer correction")
        m.mutate { $0 = base }
        m.mutate { p in for i in p.clips.indices where p.clips[i].start < 1 { p.clips[i].speed = 2;p.clips[i].duration = 3 } }
        try verifyStudio(abs((m.captionBlocks.first?.start ?? -1)-0.2)<0.001,"retime follows source clock")
        m.mutate { $0.audioTracks[0].muted = true }
        try verifyStudio(m.captionBlocks.isEmpty,"muted source speech stays out of the composite")
        m.mutate { $0 = base }
        m.selection = []
        m.seek(to:1.7);m.splitAtPlayhead()
        try verifyStudio(m.captionBlocks.map(\.text).joined().components(separatedBy:"抖音").count == 3,
                         "blade through a source word does not double subtitle text")
        m.mutate { p in
            p = base
            p.clips[1].captionTake = CaptionTake(id:UUID(),words:sourceExample.words.map { w in var v = w;v.uncertainSource = true;return v })
        }
        let prior = m.project.sourceCaptions
        m.setCaptionText(m.captionBlocks[0],to:"无法分辨的合声")
        try verifyStudio(m.project.sourceCaptions == prior,"overlapping mix cannot rewrite a camera transcript")
    }
}

extension SelfTest {
    static func checkInlineTimeline(_ url:URL,dir:URL) async throws {
        let m = try await interviewFixture(url,transcript:sourceExample)
        defer { m.leaveSource();m.forgetSlot() }
        let s = m.interview, original = m.project, id = original.assets[0].id
        let ref = AgentReference(original.assets[0])
        let context = AgentTurnContext(m,references:[ref])
        let prompt = "展示素材块和时间线区间"
        let catalog = AgentReplyCatalog(on:m,context:context,prompt:prompt)
        let body = """
        **原素材**，可以调整入点和出点。
        ~~~editroom
        {"kind":"source","ref":"s1","startMs":1000,"endMs":6000,"layers":["video","audio","captions"]}
        ~~~
        时间线里的 **同一段**，两边保留了上下文。
        ~~~editroom
        {"kind":"timeline","startMs":2000,"endMs":5000}
        ~~~
        """
        let parts = catalog.parse(body)
        try verifyStudio(parts.count == 4 && parts.compactMap(\.component).count == 2 &&
                         (catalog.data["cues"] as? [[String:Any]])?.isEmpty == true,"verified inline parts in Markdown order")
        for payload in [
            #"{"kind":"timeline","startMs":0,"endMs":3000,"delete":true}"#,
            #"{"kind":"source","ref":"s2","startMs":0,"endMs":4000,"layers":["audio"]}"#,
            #"{"kind":"timeline","startMs":-100,"endMs":4000}"#,
            #"{"kind":"timeline","startMs":1100,"endMs":100}"#,
            #"{"kind":"timeline","startMs":1,"endMs":99999999}"#,
            #"{"kind":"caption","ref":"c1","after":"篡改"}"#,
            #"{"kind":"execute","url":"file:///unknown"}"#] {
            let rejected = catalog.parse("~~~editroom\n\(payload)\n~~~")
            try verifyStudio(rejected.compactMap(\.component).isEmpty && rejected.first?.text?.contains(payload) == false,
                             "untrusted response cannot edit or leak raw payload")
        }
        for layer in ["audio","video"] {
            let single = "~~~editroom\n{\"kind\":\"source\",\"ref\":\"s1\",\"startMs\":1000,\"endMs\":4000,\"layers\":[\"\(layer)\"]}\n~~~"
            guard let component = catalog.parse(single).first?.component else { throw MCPToolError("single-layer preview") }
            let state = AgentRangeState(component,on:m)
            state.append(on:m)
            try verifyStudio(m.project.clips.count == original.clips.count+1 &&
                             m.project.clips.contains { $0.start >= original.duration &&
                                 $0.kind == (layer == "audio" ? .audio : .video) && $0.linkID == nil },
                             "\(layer) alone appends only the requested media")
            m.undo()
            try verifyStudio(m.project == original,"standalone media undo leaves no link or caption")
        }
        s.beginMessage(prompt,context:context)
        s.present(body,from:catalog,prompt:prompt)
        m.showAgentPanel(true)
        try await studioSnapshot(ContentView(model:m),width:1540,height:1150,url:dir.appendingPathComponent("inline-native.jpg")) { host in
            try await Task.sleep(for:.milliseconds(680))
            guard let web = descendants(host,AgentThread.Page.self).first,let window = host.window else { throw MCPToolError("No conversation") }
            let views = descendants(host,AgentRangeCanvas.self)
            guard let source = views.first(where:{ $0.state.source == id }),
                  let timeline = views.first(where:{ $0.state.source == nil }) else { throw MCPToolError("Missing inline canvases: \(views.count)") }
            let order = try await web.evaluateJavaScript("Array.from(document.querySelectorAll('article:last-child .delivery,article:last-child strong')).map(e=>e.tagName).join(',')") as? String
            try verifyStudio(order == "STRONG,DIV,STRONG,DIV" && m.project == original && views.count == 2,
                             "two native cards between real Markdown paragraphs")
            let frame = WebFrame(frame:web.bounds)
            frame.page = try await web.takeSnapshot(configuration:nil)
            web.addSubview(frame)
            try studioFrame(host,dir.appendingPathComponent("inline-messages.jpg"))
            frame.removeFromSuperview()
            @MainActor func key(_ code:UInt16,_ text:String,_ modifiers:NSEvent.ModifierFlags = []) throws {
                guard let e = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:modifiers,timestamp:CACurrentMediaTime(),
                        windowNumber:window.windowNumber,context:nil,characters:text,charactersIgnoringModifiers:text,isARepeat:false,keyCode:code),
                      KeyCommands.route(e,m,in:window) else { throw MCPToolError("Key routing \(text)") }
            }
            @MainActor func mouse(_ view:AgentRangeCanvas,_ time:Double) throws {
                let r = view.state.range
                let x = (time-r.offset)/r.span*view.bounds.width
                let point = view.convert(CGPoint(x:x,y:8),to:nil)
                for type:NSEvent.EventType in [.leftMouseDown,.leftMouseDragged,.leftMouseUp] {
                    guard let e = NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:CACurrentMediaTime(),
                         windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1) else { throw MCPToolError("Mouse input") }
                    switch type { case .leftMouseDown:view.mouseDown(with:e);case .leftMouseDragged:view.mouseDragged(with:e);default:view.mouseUp(with:e) }
                }
            }
            let before = m.playhead,zoom = source.state.range.zoom
            try mouse(source,2);try key(34,"i")
            try mouse(source,4);try key(31,"o")
            try key(24,"=",.command)
            try verifyStudio(source.state.range.zoom > zoom && m.playhead == before && m.browser.target?.id == id &&
                             abs(source.state.range.lower-2)<0.04 && abs(source.state.range.upper-4)<0.05,
                             "source click, I/O and zoom remain in source clock")
            try key(27,"-",.command)
            source.state.append(on:m)
            try verifyStudio(m.project.duration > original.duration+1.9 && m.project.duration < original.duration+2.1,
                             "append uses actual marked media")
            m.undo()
            try mouse(timeline,3.5)
            try verifyStudio(abs(m.playhead-3.5)<0.04 && m.project == original,"range scrub drives the real timeline")
            m.selection = []
            try key(40,"k",.command)
            try verifyStudio(m.project.clips.count == original.clips.count+2,"range split edits real linked clips")
            m.undo()
            try verifyStudio(m.project == original,"range split uses normal undo")
            let question = "这段是从哪取的？"
            s.beginMessage(question,context:AgentTurnContext(m))
            s.answer("来自素材库和当前时间线。",to:question)
            try await Task.sleep(for:.milliseconds(380))
            let history = try await web.evaluateJavaScript("document.querySelectorAll('article:first-child .delivery').length===2 && document.querySelectorAll('article:last-child .delivery').length===0") as? Bool
            try verifyStudio(history == true,"both deliveries stay with their own reply")
        }
        m.seek(to:0.6)
        let correction = AgentReplyCatalog(on:m,context:context,prompt:"时间线字幕校对建议")
        guard let card = correction.parse("~~~editroom\n{\"kind\":\"caption\",\"ref\":\"c1\",\"after\":\"这次体验飞书工作\"}\n~~~").first?.component,
              case .caption(nil,_,_) = card.body else { throw MCPToolError("No timeline correction") }
        try verifyStudio(m.project == original && card.accept(on:m) && !card.accept(on:m) &&
                         m.inspectorRows(id).first?.text.contains("飞书") == true,"review before apply, one source write and stale card blocked")
        m.undo()
        try verifyStudio(m.project == original,"single undo for a reviewed correction")
    }

    static func checkLiveViews(_ url:URL,dir:URL) async throws {
        let m = try await interviewFixture(url,transcript:sourceExample)
        defer { m.interview.reset();m.forgetSlot() }
        let s = m.interview,original = m.project,ref = AgentReference(original.assets[0])
        s.bind(ref)
        try await s.submit(ref.token+" 展示原素材第 1 秒至第 6 秒的素材块，视频、声音和字幕三层都要。",on:m)
        let session = s.dialog.identity
        guard let first = s.replyParts?.compactMap(\.component).first,
              case .source(_,_,let span,let layers) = first.body, span == 1..<6, layers.count == 3, session != nil
        else { throw MCPToolError("No real source card: \(s.reply.prefix(140))") }
        try await s.submit("再给我看当前时间线区间，从第 2 秒到第 5 秒。",on:m)
        guard let second = s.replyParts?.compactMap(\.component).first,case .timeline(let range) = second.body,
              range == 2..<5,session == s.dialog.identity else { throw MCPToolError("No real range: \(s.reply.prefix(140))") }
        try await s.submit("给我一张当前时间线的字幕校对卡片。把第一句里的豆包改成飞书，其余保持原文。",on:m)
        guard let last = s.replyParts?.compactMap(\.component).first,case .caption(nil,_,let after) = last.body,
              after.contains("飞书") else { throw MCPToolError("No real correction: \(s.reply.prefix(140))") }
        try verifyStudio(session == s.dialog.identity && m.project == original,"Codex thread kept across three display-only deliveries")
        let output = dir.appendingPathComponent("live-views.jpg")
        let panel = InterviewPanel(model:m,session:s,compact:false)
        try await studioSnapshot(panel,width:398,height:1600,url:output) { host in
            guard let web = descendants(host,AgentThread.Page.self).first else { throw MCPToolError("No live thread") }
            var rendered = false
            for _ in 0..<60 {
                host.layoutSubtreeIfNeeded()
                let ordered = try await web.evaluateJavaScript("""
                    Array.from(document.querySelectorAll('article')).slice(-3)
                      .map(a=>a.querySelectorAll('.delivery').length).join(',') === '1,1,1'
                    """) as? Bool
                if ordered == true, descendants(host,AgentRangeCanvas.self).count == 2 {
                    rendered = true
                    break
                }
                try await Task.sleep(for:.milliseconds(50))
            }
            try verifyStudio(rendered,"three live replies each own their delivery")
            try await Task.sleep(for:.milliseconds(420))
            let overlay = WebFrame(frame:web.bounds)
            overlay.page = try await web.takeSnapshot(configuration:nil)
            web.addSubview(overlay)
            defer { overlay.removeFromSuperview() }
            try studioFrame(host,output)
            TestRuntime.verify()
        }
        log("LIVE VIEWS PASS")
    }
}
