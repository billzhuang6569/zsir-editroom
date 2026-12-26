import AppKit
import SwiftUI
import QuartzCore
import WebKit

extension SelfTest {
    // Explicitly await WebKit's result. The completion-handler overload with
    // an omitted handler returns Void even if the script returned a value.
    @discardableResult
    static func evaluateFixture(_ web:WKWebView,_ js:String,_ args:[String:Any]) async throws -> Any? {
        try await withCheckedThrowingContinuation { continuation in
            web.callAsyncJavaScript(js,arguments:args,in:nil,in:.page) { result in
                continuation.resume(with:result)
            }
        }
    }

    /// Optional, offline long-document acceptance. Use an isolated movie and
    /// a transcript rather than opening or saving the user's editing project.
    static func verifySourceDocument(_ movie:URL,words:URL,dir:URL) async throws {
        let transcript = try JSONDecoder().decode(Transcript.self,from:Data(contentsOf:words))
        let m = try await interviewFixture(movie,transcript:transcript)
        defer { m.leaveSource(); m.forgetSlot() }
        let original = m.project, asset = original.assets[0], time = m.playhead
        let workspace = Workspace(testing:m)
        let host = VStack(spacing:0) {
            EditorToolbarRow(workspace:workspace).frame(height:42).background(Theme.panel)
            ContentView(model:m)
        }
        try await studioSnapshot(host,width:1780,height:1020,url:dir.appendingPathComponent("workspace.jpg")) { view in
            m.reviewSource(asset,at:0)
            for _ in 0..<100 {
                view.layoutSubtreeIfNeeded()
                if let web = m.contentSession.webView, web.window === view.window,
                   m.contentSession.document.assetID == asset.id, !m.contentSession.document.words.isEmpty,
                   let strip = descendants(view,SourceStripView.self).first, strip.bounds.width > 0 { break }
                try await Task.sleep(for:.milliseconds(40))
            }
            guard let window = view.window, let web = m.contentSession.webView,
                  web.window === window, let strip = descendants(view,SourceStripView.self).first,
                  strip.bounds.width > 0 else {
                throw MCPToolError("No source viewer. Review \(m.sourceReviewID == asset.id), document \(m.contentSession.document.assetID == asset.id), web \(m.contentSession.webView != nil), strip \(descendants(view,SourceStripView.self).count)")
            }
            let doc = m.contentSession.document
            try verifyStudio(doc.assetID == asset.id && doc.words.count == transcript.words.count &&
                             doc.words.map(\.start) == transcript.words.map(\.start) &&
                             doc.words.count > 12 && m.browser.range.zoom == 1,"source document: \(doc.words.count) words at full width")
            for fraction in [0.09,0.87,0.22] {
                let t = fraction * asset.duration
                guard let i = doc.words.indices.filter({ doc.words[$0].end-doc.words[$0].start > 0.12 }).min(by:{
                    abs(doc.words[$0].start-t) < abs(doc.words[$1].start-t)
                }) else { throw MCPToolError("No usable samples") }
                let word = doc.words[i]
                let at = (word.start+word.end)/2
                let p = strip.convert(NSPoint(x:at/asset.duration*strip.bounds.width,y:20),to:nil)
                guard let event = NSEvent.mouseEvent(with:.mouseMoved,location:p,modifierFlags:[],timestamp:CACurrentMediaTime(),
                        windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:0,pressure:0) else { throw MCPToolError("No pointer") }
                strip.mouseMoved(with:event)
                // The decoder and the web process have separate queues. Wait for this
                // word in both. A frame left over from the previous seek isn't a match.
                let began = CACurrentMediaTime()
                var firstFrame: Int?, readyAt: Double?
                var frame = false, matching = false, visible = false
                repeat {
                    try await Task.sleep(for:.milliseconds(40))
                    let current = m.sourcePreview.current
                    frame = current?.asset.id == asset.id && current?.image != nil && abs((current?.time ?? -1)-at)<0.06
                    guard frame, m.contentSession.activeIndex == i else { readyAt = nil;continue }
                    if firstFrame == nil { firstFrame = Int((CACurrentMediaTime()-began)*1000) }
                    let result = try await evaluateFixture(web,"""
                        const parts = Array.from(document.querySelectorAll('.playing'))
                        const match = parts.length > 0 && parts.map(el=>el.textContent).join('').trim() === word.trim()
                        return {match,visible:match && parts.every(el=>{
                            const b=el.getBoundingClientRect()
                            return b.height>0 && b.top>=-1 && b.bottom<=innerHeight+1
                        })}
                        """,["word":word.text]) as? [String:Bool]
                    matching = result?["match"] == true
                    visible = result?["visible"] == true
                    if visible {
                        if let readyAt, CACurrentMediaTime()-readyAt >= 0.15 { break }
                        if readyAt == nil { readyAt = CACurrentMediaTime() }
                    } else { readyAt = nil }
                } while CACurrentMediaTime()-began < 6
                let stable = readyAt.map { CACurrentMediaTime()-$0 >= 0.15 } ?? false
                let render = readyAt.map { Int(($0-began)*1000) } ?? -1
                log("SOURCE sync frame=\(frame) index=\(m.contentSession.activeIndex == i) word=\(matching) visible=\(visible) frameMs=\(firstFrame ?? -1) renderMs=\(render)")
                try verifyStudio(stable && visible && matching && frame && m.contentSession.activeIndex == i &&
                                 abs((m.sourcePreview.current?.time ?? -1)-at)<0.06 && m.playhead == time &&
                                 m.project == original,"visible words and decoded frame agree at \(ContentWorkspace.stamp(at))")
            }
            let overlay = WebFrame(frame:web.bounds)
            overlay.page = try await web.takeSnapshot(configuration:nil)
            web.addSubview(overlay)
            try studioFrame(view,dir.appendingPathComponent("source-document.jpg"))
            overlay.removeFromSuperview()
            let start = m.contentSession.activeIndex
            let pressed = try await evaluateFixture(web,"""
                const current=document.querySelector('.playing')
                const b=current?.getClientRects()[0]
                if(!b) return false
                const x=b.left+b.width*0.78, y=b.top+b.height/2
                for(const type of ['mousedown','mouseup']) {
                    const target=document.elementFromPoint(x,y)
                    if(!target) return false
                    target.dispatchEvent(new MouseEvent(type,{bubbles:true,clientX:x,clientY:y}))
                }
                return true
                """,[:]) as? Bool
            for _ in 0..<80 where m.mediaSelection != [asset.id] || m.browser.range.time-doc.words[start].start > 0.04 ||
                                    m.sourcePreview.current?.time != m.browser.range.time {
                try await Task.sleep(for:.milliseconds(30))
            }
            try verifyStudio(pressed == true && m.mediaSelection == [asset.id] && m.contentSession.activeIndex == start &&
                             abs(m.browser.range.time-doc.words[start].start)<0.04 && m.playhead == time,
                             "clicking the right side of a word in the scrolled document seeks its first source frame")
            let sourceFrame = m.browser.range.cursor
            try verifyStudio(m.performSource(.setIn) && m.browser.range.start == sourceFrame && m.project == original,
                             "the clicked word sets an exact source in point without editing the timeline")
            m.performSource(.clearInOut)
            m.contentSession.choose(start..<min(start+10,doc.words.count))
            guard let pick = m.contentSession.selection else { throw MCPToolError("No selection") }
            let inserted = m.insertContent(pick,at:original.duration+1)
            let clips = m.project.clips.filter { $0.start >= original.duration }
            try verifyStudio(inserted && clips.count == 2 && clips.allSatisfy {
                $0.assetID == asset.id && abs($0.sourceStart-pick.start)<0.05
            } && clips[0].linkID != nil && clips[0].linkID == clips[1].linkID,"selected words insert the source picture and linked sound")
            m.undo()
            try verifyStudio(m.project == original,"undo restores the isolated edit")
            // Reproduce the pencil path in a long, scrolled source. Real words
            // only stay in this local, isolated workspace. Never log them.
            let at = min(398,asset.duration*0.86)
            m.reviewSource(asset,at:at)
            let matching = doc.words.indices.min { abs(doc.words[$0].start-at) < abs(doc.words[$1].start-at) }
            guard let i = matching else { throw MCPToolError("No test phrase") }
            m.contentSession.load(doc,select:ContentSelection(doc,i..<min(i+4,doc.words.count)))
            m.editContentCaption()
            for _ in 0..<70 where !(window.firstResponder is CaptionNativeText) {
                try await Task.sleep(for:.milliseconds(40))
            }
            try await Task.sleep(for:.milliseconds(520))
            view.layoutSubtreeIfNeeded()
            try studioFrame(view,dir.appendingPathComponent("pencil-before-typing.jpg"))
            let visible = descendants(view,CaptionNativeCell.self).filter { $0.visibleRect.height > 12 }
            log("SOURCE focus section=\(m.inspectorSection) visible=\(visible.count) selected=\(visible.filter(\.selected).count) first=\(String(describing:window.firstResponder.map { type(of:$0) })) height=\((window.firstResponder as? CaptionNativeText)?.visibleRect.height ?? -1)")
            guard m.inspectorSection == .captions, let editor = window.firstResponder as? CaptionNativeText, let cell = editor.superview as? CaptionNativeCell,
                  cell.visibleRect.height > 12, let row = m.inspectorRows(asset.id).first(where:{ $0.id == cell.rowID }) else {
                throw MCPToolError("Source pencil did not focus its native caption")
            }
            try verifyStudio(row.start <= doc.words[i].end && row.end >= doc.words[i].start &&
                             cell.current && m.captionInspectorSourceID == asset.id && m.project == original,
                             "source pencil opens the matching editable line at \(ContentWorkspace.stamp(at))")
            try studioFrame(view,dir.appendingPathComponent("source-pencil.jpg"))
            editor.insertText("校样",replacementRange:NSRange(location:0,length:0))
            window.makeFirstResponder(nil)
            try await Task.sleep(for:.milliseconds(160))
            try verifyStudio(m.project.clips == original.clips && m.contentDocument(asset.id).words.map(\.text).joined().contains("校样") &&
                             !m.sourceDifferences.isEmpty,"typing changes source prose and leaves the old timeline for review")
            m.undo()
            try verifyStudio(m.project == original,"undo restores real source and all occurrences")
            TestRuntime.verify()
        }
    }

    static func descendants<T:NSView>(_ view:NSView,_ type:T.Type) -> [T] {
        if let n = view as? T { return [n] }
        return view.subviews.flatMap { descendants($0,type) }
    }

    static func studioFrame(_ view:NSView,_ url:URL) throws {
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { throw MCPToolError("Screen unavailable") }
        view.cacheDisplay(in:view.bounds,to:rep)
        guard let bytes = rep.representation(using:.jpeg,properties:[.compressionFactor:0.93]) else { throw MCPToolError("No frame") }
        try bytes.write(to:url)
    }

    static func verifyWindow(_ url:URL,dir:URL) async throws {
        let m = try await interviewFixture(url)
        defer { m.forgetSlot() }
        let a = m.project.assets[0]
        let workspace = Workspace(testing:m)
        let host = VStack(spacing:0) {
            EditorToolbarRow(workspace:workspace).frame(height:42).background(Theme.panel)
            ContentView(model:m)
        }
        m.seek(to:0.75)
        let wide = CGFloat(1512)
        try await studioSnapshot(host,width:wide,height:940,url:dir.appendingPathComponent("01-workspace.jpg")) { view in
            guard let window = view.window, m.timelineCanvas?.window === window else { throw MCPToolError("Missing timeline view") }
            let saved = m.project, scale = m.view.pps, position = m.playhead
            try await checkSourceReview(m,view:view,window:window,asset:a,dir:dir)
            @MainActor func key(_ code:UInt16,_ chars:String,_ flags:NSEvent.ModifierFlags = .command) throws -> Bool {
                guard let e = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,timestamp:CACurrentMediaTime(),
                    windowNumber:window.windowNumber,context:nil,characters:chars,charactersIgnoringModifiers:chars,isARepeat:false,keyCode:code)
                else { throw MCPToolError("No keyboard event") }
                return KeyCommands.route(e,m,in:window)
            }
            _ = window.makeFirstResponder(nil)
            m.mediaSelection = [a.id]
            m.focusArea(.media)
            for _ in 0..<100 {
                if !m.browser.range.grid.points.isEmpty { break }
                try await Task.sleep(for:.milliseconds(25))
            }
            m.browser.range.cursor = 240
            try verifyStudio(try key(34,"i",[]),"I key at 240")
            m.browser.range.cursor = 419
            try verifyStudio(try key(31,"o",[]),"O key at 419")
            m.browser.pointer = 0.375
            let origin = m.browser.range.offset + 0.375*m.browser.range.span
            let handled = try key(24,"+",[.command,.shift])
            let error = abs(m.browser.range.offset+0.375*m.browser.range.span-origin)
            try verifyStudio(handled && m.browser.range.zoom == 2 && error < 1.0/30 && m.view.pps == scale &&
                m.project == saved && m.playhead == position,"Cmd+ follows source, preserves cursor and timeline")
            KeyCommands.performMenu(.zoomIn,m,in:window)
            try verifyStudio(m.browser.range.zoom == 4 && m.view.pps == scale,"menu zoom follows focused media")
            _ = try key(27,"-")
            try verifyStudio(m.browser.range.zoom == 2 && m.view.pps == scale,"Cmd- follows source")
            try await Task.sleep(for:.milliseconds(210))
            try studioFrame(view,dir.appendingPathComponent("02-source.jpg"))
            let other = NSWindow(contentRect:NSRect(x:0,y:0,width:300,height:220),styleMask:[.borderless],backing:.buffered,defer:false)
            defer { other.orderOut(nil) }
            KeyCommands.performMenu(.zoomIn,m,in:other)
            try verifyStudio(m.browser.range.zoom == 2 && m.view.pps == scale,"second window cannot zoom first")
            let field = NSTextView(frame:NSRect(x:0,y:0,width:90,height:20))
            view.addSubview(field)
            guard window.makeFirstResponder(field) else { throw MCPToolError("No input focus") }
            field.setMarkedText("今天",selectedRange:NSRange(location:1,length:0),replacementRange:NSRange(location:NSNotFound,length:0))
            _ = try key(24,"=")
            KeyCommands.performMenu(.zoomOut,m,in:window)
            try verifyStudio(m.browser.range.zoom == 2 && m.view.pps == scale,"text composition blocks both zoom paths")
            field.unmarkText()
            window.makeFirstResponder(nil)
            field.removeFromSuperview()
            m.focusArea(.timeline)
            KeyCommands.performMenu(.zoomIn,m,in:window)
            try verifyStudio(m.browser.range.zoom == 2 && m.view.pps > scale,"timeline focus restores timeline zoom")
            m.mediaSelection = []
            m.focusArea(.media)
            _ = try key(24,"=")
            try verifyStudio(m.view.pps > scale && m.project == saved,"unselected media cannot edit the sequence")
            m.focusArea(.timeline)
            @MainActor func divider() throws -> CGFloat {
                view.layoutSubtreeIfNeeded()
                guard let inspector = descendants(view,MagicAnchor.AnchorView.self).first(where:{$0.key=="inspector"})
                else { throw MCPToolError("No inspector boundary") }
                return inspector.convert(inspector.bounds,to:nil).minX
            }
            let left = try divider()
            var drift:CGFloat = 0, times:[Double] = []
            let panels:[InspectorPanel] = [.captions,.content,.details]
            for round in 0..<30 {
                for k in 0..<4 {
                    let began = CACurrentMediaTime()
                    if k != 3 { m.agentPanelOpen = false; m.inspectorSection = panels[k] }
                    else { m.agentPanelOpen = true }
                    try await Task.sleep(for:.milliseconds(12))
                    let anchor = try divider()
                    times.append((CACurrentMediaTime()-began)*1000)
                    drift = max(drift,abs(anchor-left))
                    if round == 0 {
                        try await Task.sleep(for:.milliseconds(360))
                        try studioFrame(view,dir.appendingPathComponent("0\(3+k)-\(["captions","document","details","assistant"][k]).jpg"))
                    }
                }
            }
            log(String(format:"46B 120 switches, edge %.2f, max drift %.2f pt, settle sample P95 %.1f ms, max %.1f ms",left,drift,times.sorted()[113],times.max() ?? 0))
            try verifyStudio(drift <= 1 && m.project == saved,"30 inspector cycles with assistant and web document")
            m.agentPanelOpen = false
            m.inspectorSection = .content
            m.contentExpanded = true
            try await Task.sleep(for:.milliseconds(160))
            let expanded = try divider()
            m.inspectorSection = .captions
            try await Task.sleep(for:.milliseconds(160))
            let still = try divider()
            m.contentExpanded = false
            try await Task.sleep(for:.milliseconds(160))
            let restored = try divider()
            try verifyStudio(expanded < left && abs(expanded-still) <= 1 && abs(restored-left) <= 1,"explicit expand and restore shared across tabs")
        }
        for count in [1,2,12] {
            let fits = (120...1000).allSatisfy { w in
                let limit = TabStrip.capacity(count:count,width:CGFloat(w))
                let titles = (limit.minimum+2)*CGFloat(limit.limit)
                let buttons = 26 + limit.more + (limit.more > 0 ? 4 : 0)
                return limit.limit >= 1 && limit.limit <= count && (limit.limit == count) == (limit.more == 0)
                    && titles + buttons <= CGFloat(w)
            }
            try verifyStudio(fits, "narrow bar reserves room for new tab, overflow menu and assistant")
        }
        m.addTimeline()
        try await studioSnapshot(EditorToolbarRow(workspace:workspace).frame(height:42).background(Theme.panel),
                                 width:680,height:44,url:dir.appendingPathComponent("narrow.jpg"))
        let named = NSMenuItem(title:"Copy",action:#selector(NSWindow.makeKeyAndOrderFront(_:)),keyEquivalent:"")
        let edit = NSMenuItem(title:"Copy",action:#selector(NSText.copy(_:)),keyEquivalent:"c")
        try verifyStudio(MenuCleanup.systemTitle(named) == nil && MenuCleanup.systemTitle(edit) == ui("拷贝","Copy"),
                         "system menu follows editor language without renaming a document")
        if let bar = NSApp.mainMenu, let file = bar.items.first(where:{ ["File","文件"].contains($0.title) }) {
            file.title = ui("File","文件")
            try await Task.sleep(for:.milliseconds(120))
            try verifyStudio(file.title == ui("文件","File"),"replaced File heading returns to the editor locale")
        }
    }

    /// Exercise the review path on the real viewer and transcript, with all
    /// pointer/keyboard input limited to the hidden self-test window.
    private static func checkSourceReview(_ m:EditorModel,view:NSView,window:NSWindow,asset:MediaAsset,dir:URL) async throws {
        let base = m.project, cursor = m.playhead, before = m.mediaSelection
        m.inspectorSection = .details
        m.reviewSource(asset,at:1)
        for _ in 0..<60 where m.contentSession.webView == nil || m.contentSession.document.words.isEmpty {
            try await Task.sleep(for:.milliseconds(45))
        }
        try await Task.sleep(for:.milliseconds(380))
        view.layoutSubtreeIfNeeded()
        guard let strip = descendants(view,SourceStripView.self).first, let web = m.contentSession.webView,
              let library = MagicAnchors.rect("library"), let viewer = MagicAnchors.rect("viewer") else {
            throw MCPToolError("Missing source strip, viewer or transcript")
        }
        let rect = strip.convert(strip.bounds,to:nil)
        try verifyStudio(rect.minX > library.maxX && rect.maxY <= viewer.minY + 1 && rect.width > 280 &&
                         abs(rect.midX-viewer.midX)<2, "source strip is centred below the viewer, outside Media")
        try verifyStudio(m.mediaSelection == before && m.inspectorSection == .content &&
                         m.contentSession.document.assetID == asset.id,"hover opens the correct transcript without selecting an asset")
        let time = 2.4
        let pt = strip.convert(CGPoint(x:time / m.browser.range.span * strip.bounds.width,y:23),to:nil)
        guard let event = NSEvent.mouseEvent(with:.mouseMoved,location:pt,modifierFlags:[],timestamp:CACurrentMediaTime(),
            windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:0,pressure:0) else { throw MCPToolError("Missing hover") }
        strip.mouseMoved(with:event)
        strip.mouseExited(with:event)
        for _ in 0..<60 where m.contentSession.activeIndex != 1 || abs((m.sourcePreview.current?.time ?? -2)-time) > 0.04 {
            try await Task.sleep(for:.milliseconds(40))
        }
        let highlighted = try await web.evaluateJavaScript("document.querySelector('.playing')?.textContent") as? String
        try verifyStudio(abs(m.browser.range.time - time)<0.04 && abs((m.sourcePreview.current?.time ?? -2)-time)<0.04 &&
                         highlighted?.contains("成本下降") == true && m.playhead == cursor && !m.browser.range.marked,
                         "strip hover keeps the source picture and corresponding words without moving timeline or marks")
        let frame = WebFrame(frame:web.bounds)
        frame.page = try await web.takeSnapshot(configuration:nil)
        web.addSubview(frame)
        try studioFrame(view,dir.appendingPathComponent("02-source-content.jpg"))
        frame.removeFromSuperview()
        @MainActor func clickWord(_ text:String,index:Int,command:Bool = false) async throws -> Bool {
          let clicked = try await evaluateFixture(web,"""
            const walk = document.createTreeWalker(document.querySelector('.ProseMirror'),NodeFilter.SHOW_TEXT)
            while(walk.nextNode()) {
              const node = walk.currentNode, at=node.textContent.indexOf(text)
              if(at<0) continue
              const r=document.createRange()
              r.setStart(node,at);r.setEnd(node,at+1)
              const b=r.getBoundingClientRect()
              const x = b.left+b.width*0.25, y = b.top+b.height/2
              const hit = document.elementFromPoint(x,y)
              if(!hit) return false
              window.lastSourceCheck = {x,y,box:[b.x,b.y,b.width,b.height],tag:hit.tagName,cls:hit.className,
                attached:hit.isConnected,offset:at,range:document.caretRangeFromPoint(x,y)?.startOffset}
              for (const type of ['mousedown','mouseup']) {
                const target = document.elementFromPoint(x,y)
                if(!target) return false
                target.dispatchEvent(new MouseEvent(type,{bubbles:true,metaKey:command,clientX:x,clientY:y}))
              }
              return true
            }
            return false
          """,["text":text,"command":command]) as? Bool
          for _ in 0..<50 {
              if command ? m.sourceReviewID == nil : m.contentSession.activeIndex == index { break }
              try await Task.sleep(for:.milliseconds(30))
          }
          log("46B source click: found \(clicked == true), expected \(index), active \(m.contentSession.activeIndex), source \(m.browser.range.time), decoded \(m.sourcePreview.current?.time ?? -1), edit \(m.playhead)")
          if !command && m.contentSession.activeIndex != index {
              let diagnostics = try await web.evaluateJavaScript("JSON.stringify(window.lastSourceCheck)") as? String
              log("46B source geometry \(diagnostics ?? "none") selection \(m.contentSession.selection != nil)")
          }
          return clicked == true
        }
        let clicked = try await clickWord("开头",index:3)
        try verifyStudio(clicked && abs(m.browser.range.time-5.1)<0.04 && m.contentSession.activeIndex == 3 &&
                         m.playhead == cursor && m.project == base, "a source word seeks the source even when already used")
        let scale = m.view.pps
        try verifyStudio(window.makeFirstResponder(web),"the source transcript can own keyboard focus")
        KeyCommands.performMenu(.zoomToFit,m,in:window)
        KeyCommands.performMenu(.zoomIn,m,in:window)
        try verifyStudio(m.browser.range.zoom == 2 && m.view.pps == scale && m.playhead == cursor,
                         "menu zoom after a word click affects only the source strip")
        KeyCommands.performMenu(.zoomToFit,m,in:window)
        // Show a document with a shorter cut, without trimming the project under test.
        var shorter = base
        for i in shorter.clips.indices { shorter.clips[i].duration = 7 }
        let mixed = m.contentDocument(asset.id,project:shorter)
        try verifyStudio(mixed.words.map(\.id) == m.contentSession.document.words.map(\.id) &&
                         mixed.words.count == 5 && mixed.words.last?.uses.isEmpty == true,
                         "shorter edits preserve source words when a clip uses the implicit first audio stream")
        m.contentSession.load(mixed)
        try await Task.sleep(for:.milliseconds(180))
        let unused = try await clickWord("才可以",index:4)
        try verifyStudio(mixed.words.last?.uses.isEmpty == true && unused && abs(m.browser.range.time-7)<0.04 &&
                         m.contentSession.activeIndex == 4 && m.playhead == cursor && m.project == base,
                         "unused source words are navigable without a timeline occurrence")
        let used = try await clickWord("开头",index:3,command:true)
        try verifyStudio(used && abs(m.playhead-5.1)<0.04 && m.sourceReviewID == nil && m.inspectorSection == .details,
                         "Command-click on an underlined source word returns to its timeline occurrence and prior inspector")
        m.seek(to:cursor)
        try await Task.sleep(for:.milliseconds(130))
        try verifyStudio(m.browser.target == nil && m.sourcePreview.current == nil &&
                         descendants(view,SourceStripView.self).isEmpty && m.project == base && m.playhead == cursor,
                         "returning to the edit closes the source strip and preserves the edit")
        m.contentSession.load(m.contentDocument(nil))
        m.contentSession.pinned = true
        m.reviewSource(asset,at:1)
        try verifyStudio(m.contentSession.document.assetID == nil && m.inspectorSection == .details,
                         "a pinned document is never replaced by a skim")
        m.finishSourceReview()
        m.contentSession.pinned = false
        m.agentPanelOpen = true
        m.interview.input = "还在输入"
        m.reviewSource(asset,at:2)
        try verifyStudio(m.agentPanelOpen && m.interview.input == "还在输入","hover keeps an unfinished Agent message")
        m.finishSourceReview()
        m.interview.input = ""
        let composer = AssistantTextView(frame:.zero)
        try verifyStudio(LibraryView.allowsSourceReview(composer) && !LibraryView.allowsSourceReview(NSTextView(frame:.zero)),
                         "an empty Agent composer yields to a skim while a text editor keeps focus")
        composer.string = "草稿"
        try verifyStudio(!LibraryView.allowsSourceReview(composer),"a composer with text keeps focus")
        m.reviewSource(asset,at:3)
        try verifyStudio(!m.agentPanelOpen && m.inspectorSection == .content,"a skim opens Content from an idle panel")
        m.focusArea(.timeline)
        try verifyStudio(m.agentPanelOpen && m.inspectorSection == .details && m.sourceReviewID == nil,
                         "timeline focus restores the previous Agent panel")
        m.agentPanelOpen = false
        m.leaveSource()
        TestRuntime.verify()
    }
}
