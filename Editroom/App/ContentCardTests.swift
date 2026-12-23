import AppKit
import SwiftUI
import WebKit
import QuartzCore

extension SelfTest {
    /// WebKit's remote layer can be blank in cacheDisplay after an occluded
    /// window resizes. Use its own viewport snapshot for that one layer inside
    /// the original view hierarchy, only while capturing a test screenshot.
    final class WebFrame: NSView {
        var page: NSImage?
        override func draw(_ dirtyRect: NSRect) {
            Theme.NS.panel.setFill()
            bounds.fill()
            page?.draw(in:bounds)
        }
        override func hitTest(_ point:NSPoint) -> NSView? { nil }
    }

    /// Deliver real AppKit events to the whole editor, including SwiftUI hit testing.
    /// No system pointer, real project, audio output or frontmost window is required.
    static func checkCardDrag(_ m: EditorModel, pictures: URL?, temporary: URL) async throws {
        guard TestRuntime.background else { throw MCPToolError("Background only") }
        let original = m.project
        let asset = original.assets[0]
        m.contentSession.reset()
        m.mediaSelection = []
        m.inspectorSection = .content
        m.refreshContent()
        if let pictures { try FileManager.default.createDirectory(at:pictures,withIntermediateDirectories:true) }
        try await studioSnapshot(ContentView(model:m), width:1340, height:912,
                                 url:temporary.appendingPathComponent("workspace.jpg"),dragSurface:true) { host in
            guard let window = host.window, let canvas = m.timelineCanvas, canvas.window === window,
                  let web = m.contentSession.webView else { throw MCPToolError("Missing content workspace") }
            TestRuntime.enableLocalDragEvents(window)
            var number = 0
            @MainActor func check(_ passed: Bool,_ label: String) throws {
                TestRuntime.verify()
                guard passed else { throw MCPToolError(label) }
                log("CONTENT pass \(label)")
            }
            @MainActor func send(_ kind: NSEvent.EventType,_ point: CGPoint,_ modifiers: NSEvent.ModifierFlags = []) throws {
                number += 1
                guard let e = NSEvent.mouseEvent(with:kind, location:point, modifierFlags:modifiers, timestamp:CACurrentMediaTime(),
                    windowNumber:window.windowNumber, context:nil, eventNumber:number, clickCount:1, pressure:kind == .leftMouseUp ? 0:1)
                else { throw MCPToolError("Missing pointer event") }
                window.sendEvent(e)
            }
            func settle() async throws { try await Task.sleep(for:.milliseconds(90)) }
            @MainActor func shot(_ name: String) async throws {
                guard let pictures else { return }
                var snapshot: WebFrame?
                if let view = m.contentSession.webView, view.window === window, !name.hasPrefix("drag-") {
                    let frame = WebFrame(frame:view.bounds)
                    frame.page = try await view.takeSnapshot(configuration:nil)
                    view.addSubview(frame)
                    snapshot = frame
                }
                defer { snapshot?.removeFromSuperview() }
                try studioFrame(host,pictures.appendingPathComponent(name+".jpg"))
            }
            @MainActor func select(_ query: String) async throws -> ContentDragHandle.Handle {
                guard let web = m.contentSession.webView else { throw MCPToolError("Missing transcript") }
                for _ in 0..<50 {
                    if let md = try? await web.evaluateJavaScript("contentEditor.markdown()") as? String, md.contains(query) { break }
                    try await Task.sleep(for:.milliseconds(50))
                }
                _ = try await web.evaluateJavaScript("contentEditor.find('\(query)')")
                for _ in 0..<30 {
                    try await Task.sleep(for:.milliseconds(40))
                    host.layoutSubtreeIfNeeded()
                    if let h = descendants(host,ContentDragHandle.Handle.self).first(where:{ $0.actions["append"] != nil }),
                       m.contentSession.selection?.text.contains(query) == true {
                        m.setView(pps:100,scrollX:0)
                        return h
                    }
                }
                throw MCPToolError("No card for \(query)")
            }
            let card = try await select("第一次去纽约")
            try await settle()
            guard let v = canvas.magicWindowRect(of:original.clips[0],in:original) else { throw MCPToolError("No video lane") }
            let target = CGPoint(x:canvas.magicWindowX(4.4),y:v.midY)
            guard canvas.bounds.contains(canvas.convert(target,from:nil)) else { throw MCPToolError("Drop out of frame") }
            @MainActor func point(_ x: CGFloat,_ y: CGFloat) -> CGPoint { card.convert(CGPoint(x:x,y:y),to:nil) }
            let title = point(58,16), outside = point(-90,-45), pad = point(4,card.bounds.midY)
            @MainActor func button(_ key:String) throws -> CGPoint {
                guard let current = descendants(host,ContentDragHandle.Handle.self).first(where:{ $0.actions[key] != nil }),
                      let b = current.actions[key] else { throw MCPToolError("Missing \(key) button") }
                return current.convert(NSPoint(x:b.midX,y:b.midY),to:nil)
            }
            @MainActor func drag(_ start:CGPoint,_ end:CGPoint) async throws {
                try send(.leftMouseDown,start)
                try send(.leftMouseDragged,CGPoint(x:start.x-3,y:start.y-9))
                try await Task.sleep(for:.milliseconds(20))
                try send(.leftMouseDragged,end)
                try await settle()
            }
            @MainActor func click(_ key: String) async throws {
                let start = try button(key)
                try send(.leftMouseDown,start)
                try await Task.sleep(for:.milliseconds(40))
                try send(.leftMouseUp,start)
                try await settle()
            }
            let feedback = m.contentSession.dragFeedback
            try await shot("01-selected")
            let actions = Array(card.actions.keys).sorted()
            for key in actions {
                let start = try button(key)
                try await drag(start,target)
                let clean = canvas.ghosts.isEmpty && feedback.clip == nil
                try send(.leftMouseUp,target)
                try await settle()
                try check(clean && m.project == original && m.interview.draft == nil && !m.agentPanelOpen &&
                          !m.contentSession.auditioning,"drag from \(key) never lifts, inserts or clicks")
            }
            try send(.leftMouseDown,title)
            try send(.leftMouseDragged,point(60,16))
            try send(.leftMouseUp,point(60,16))
            try check(m.project == original && canvas.ghosts.isEmpty,"slight jitter has no effect")
            let overAppend = try button("append")
            try await drag(title,overAppend)
            try send(.leftMouseUp,overAppend)
            try check(m.project == original && feedback.clip == nil,"card released over Append is not a click")
            for (zone,origin) in [("grip",point(15,card.bounds.midY)), ("duration",point(64,card.bounds.height-15)),
                                  ("padding",pad), ("trailing space",point(card.bounds.width-6,card.bounds.midY))] {
                try await drag(origin,target)
                try check(canvas.ghosts.count == 2 && feedback.clip?.canDrop == true && m.project == original,
                          "\(zone) lifts linked picture and sound before release")
                try send(.leftMouseDragged,outside)
                try send(.leftMouseUp,outside)
                try check(m.project == original && canvas.ghosts.isEmpty && feedback.clip == nil,"\(zone) release outside cancels")
            }
            try await drag(title,target)
            guard let esc = NSEvent.keyEvent(with:.keyDown,location:target,modifierFlags:[],timestamp:CACurrentMediaTime(),
                windowNumber:window.windowNumber,context:nil,characters:"\u{1b}",charactersIgnoringModifiers:"\u{1b}",
                isARepeat:false,keyCode:53) else { throw MCPToolError("No Escape event") }
            let cancelled = KeyCommands.route(esc,m,in:window)
            try send(.leftMouseDragged,target)
            try send(.leftMouseUp,target)
            try check(cancelled && m.project == original && canvas.ghosts.isEmpty && feedback.clip == nil && m.contentSession.selection != nil,
                      "Escape cancels without losing the quote or committing on mouse up")

            @MainActor func pair(_ clips:[Clip], start:Double, source:Double, length:Double) -> Bool {
                clips.count == 2 && clips.contains { $0.kind == .video } && clips.contains { $0.kind == .audio } &&
                clips[0].linkID != nil && clips[0].linkID == clips[1].linkID && clips[0].linkID != original.clips[0].linkID &&
                clips.allSatisfy { $0.assetID == asset.id && abs($0.start-start)<0.0001 &&
                    abs($0.sourceStart-source)<0.0001 && abs($0.duration-length)<0.0001 }
            }
            let near = CGPoint(x:canvas.magicWindowX(3.04),y:v.midY)
            try await drag(title,near)
            try check(pair(canvas.ghosts,start:3,source:0.4,length:1.6),"card uses timeline snapping")
            try send(.leftMouseDragged,near,.command)
            try check(pair(canvas.ghosts,start:3.04,source:0.4,length:1.6),"Command temporarily bypasses snapping for this drag")
            try send(.leftMouseDragged,near)
            try check(pair(canvas.ghosts,start:3,source:0.4,length:1.6),"releasing Command restores snapping")
            try send(.leftMouseUp,outside)
            try await drag(title,target)
            let selected = m.contentSession.selection
            m.contentSession.choose(1..<2)
            try send(.leftMouseUp,target)
            try check(m.project == original && canvas.ghosts.isEmpty && feedback.clip == nil,"new selection cancels the old drag")
            m.contentSession.selection = selected
            try await settle()
            try await drag(title,target)
            m.mutate { $0.videoTracks[1].locked = true }
            try send(.leftMouseUp,target)
            try check(m.project.clips == original.clips && canvas.ghosts.isEmpty && feedback.clip == nil,"changed timeline cancels the old drag")
            m.undo()
            try await settle()
            // With --motion46 record each actual window frame along the same
            // gesture. The cursor stays local to the test, never on the desktop.
            let recording = pictures != nil && CommandLine.arguments.contains("--motion46")
            var path = "frame,x,y\n"
            @MainActor func travel(_ from:CGPoint, _ to:CGPoint, frames:Range<Int>) async throws {
                for i in recording ? frames : (frames.upperBound-1)..<frames.upperBound {
                    let f = CGFloat(i-frames.lowerBound+1) / CGFloat(frames.count)
                    let cursor = CGPoint(x:from.x+(to.x-from.x)*f,y:from.y+(to.y-from.y)*f)
                    try send(.leftMouseDragged,cursor)
                    if recording {
                        try await Task.sleep(for:.milliseconds(24))
                        try await shot(String(format:"drag-%03d",i))
                        path += "\(i),\(cursor.x),\(host.bounds.height-cursor.y)\n"
                    }
                }
                try await settle()
            }
            let pickedUp = CGPoint(x:title.x-128,y:title.y-67)
            try send(.leftMouseDown,title)
            try await travel(title,pickedUp,frames:0..<15)
            try check(feedback.clip?.point == pickedUp && feedback.clip?.text == selected?.text && canvas.ghosts.isEmpty,
                      "picked-up clip follows the pointer before reaching the timeline")
            try await shot("02-lift")
            try await travel(pickedUp,target,frames:15..<48)
            if recording, let pictures {
                try path.write(to:pictures.appendingPathComponent("drag.csv"),atomically:true,encoding:.utf8)
            }
            try check(pair(canvas.ghosts,start:4.4,source:0.4,length:1.6) && m.project == original &&
                      feedback.clip?.point == target && feedback.clip?.picture != nil,
                      "title previews the exact timeline excerpt under the pointer")
            try await shot("03-preview")
            try send(.leftMouseUp,target)
            try await settle()
            try check(pair(Array(m.project.clips.dropFirst(2)),start:4.4,source:0.4,length:1.6) && canvas.ghosts.isEmpty,
                      "timeline excerpt lands at 4.4s, away from the 3s tail")
            try await shot("04-inserted")
            m.undo()
            try await settle()
            try check(m.project == original,"one undo restores the entire project after drop")

            m.mediaSelection = [asset.id]
            m.refreshContent()
            let sourceCard = try await select("我记得满街的灯")
            try await settle()
            var upper = original.clips[0]
            upper.trackID = original.videoTracks[1].id
            guard let v2 = canvas.magicWindowRect(of:upper,in:original) else { throw MCPToolError("No V2") }
            let trackTwo = CGPoint(x:target.x,y:v2.midY)
            m.mutate { $0.videoTracks[1].locked = true }
            m.contentSession.message = "Previous receipt"
            try await settle()
            let body = sourceCard.convert(NSPoint(x:55,y:15),to:nil)
            try await drag(body,trackTwo)
            try check(feedback.clip?.destination == .blocked && canvas.ghosts.isEmpty,"locked track rejects preview")
            try check(sourceCard.convert(NSPoint(x:55,y:15),to:nil) == body,"card stays in place while over a locked track")
            try check(m.contentSession.message == "Previous receipt","hover preserves the earlier receipt")
            try send(.leftMouseUp,trackTwo)
            try check(m.project.clips == original.clips && feedback.clip == nil,"locked track cannot receive the quote")
            m.undo()
            try await settle()
            try await drag(sourceCard.convert(NSPoint(x:55,y:15),to:nil),trackTwo)
            try send(.leftMouseUp,trackTwo)
            try await settle()
            let inserted = Array(m.project.clips.dropFirst(2))
            try check(pair(inserted,start:4.4,source:4,length:2) &&
                      Set(inserted.map(\.trackID)) == [upper.trackID,original.audioTracks[1].id],
                      "source quote lands on V2 and A2 with its own in and out points")
            let sounds = Set(inserted.filter { $0.kind == .audio && $0.usesSourceCaptions == true }.map(\.id))
            try check(!sounds.isEmpty && m.captionBlocks.contains { sounds.contains($0.clipID) && $0.text.contains("满街") },
                      "native source text drag carries the corresponding caption on A2")
            m.undo()
            try await settle()
            try check(m.project == original,"one undo restores source drop")

            // A paragraph inside a spoken token must not create an edit point.
            let manuscript = m.contentSession
            guard let word = manuscript.document.words.firstIndex(where:{ $0.text.contains("满街") }) else {
                throw MCPToolError("Missing source phrase")
            }
            m.changeContentBreak(.paragraph,index:word,offset:1)
            try await settle()
            let broken = m.project
            try check(broken.sourceBreaks != nil,"manual paragraph before a native drag")
            _ = try await web.evaluateJavaScript("contentEditor.find('我记得满街的灯')")
            try await settle()
            host.layoutSubtreeIfNeeded()
            guard let lineCard = descendants(host,ContentDragHandle.Handle.self).first(where:{ $0.actions["append"] != nil }),
                  manuscript.selection?.text.contains("我记得满街的灯") == true else {
                throw MCPToolError("Missing card across a manual paragraph")
            }
            try await drag(lineCard.convert(NSPoint(x:55,y:15),to:nil),trackTwo)
            try send(.leftMouseUp,trackTwo)
            try await settle()
            let wrapped = Array(m.project.clips.dropFirst(2))
            try check(pair(wrapped,start:4.4,source:4,length:2) &&
                      Set(wrapped.map(\.trackID)) == [upper.trackID,original.audioTracks[1].id] &&
                      m.captionBlocks.contains { row in wrapped.contains(where:{ $0.id == row.clipID }) && row.text.contains("满街") },
                      "dragging across a manual paragraph preserves the original audio, video and captions")
            m.undo()
            try await settle()
            try check(m.project == broken,"undoing a drag keeps the manuscript layout")
            m.undo()
            try await settle()
            try check(m.project == original,"undoing the paragraph restores the original source")
            _ = try await select("我记得满街的灯")
            // Exercise Stop via the real audition button, with no playback.
            m.contentSession.auditioning = true
            try await settle()
            try await click("play")
            try check(!m.contentSession.auditioning && m.project == original,"audition control only stops the preview")
            try await click("append")
            try check(pair(Array(m.project.clips.dropFirst(2)),start:3,source:4,length:2),"Append click lands only once at the end")
            m.undo()
            try await settle()
            // Exercise real inspector controls and local AppKit drags, including
            // movement between the cart and an empty stretch of the timeline.
            let session = m.contentSession
            @MainActor func tap(_ point:CGPoint) async throws {
                try send(.leftMouseDown,point)
                try await Task.sleep(for:.milliseconds(35))
                try send(.leftMouseUp,point)
                try await settle()
            }
            @MainActor func toolPoint(save:Bool) throws -> CGPoint {
                guard let r = session.floating.anchor, let view = session.webView else {
                    throw MCPToolError("Selection missing its native toolbar anchor")
                }
                let area = view.convert(view.bounds,to:nil)
                let x = min(area.width-46,max(46,r.midX))
                let y = r.minY-23 >= 17 ? r.minY-23 : min(area.height-18,r.maxY+23)
                return CGPoint(x:area.minX+x+(save ? 19:-19),y:area.maxY-y)
            }
            @MainActor func control(_ origin:ContentDragHandle.Origin) throws -> CGRect {
                guard let h = descendants(host,ContentDragHandle.Handle.self).first(where:{ $0.origin == origin }) else {
                    throw MCPToolError("Missing shelf drag source")
                }
                return h.convert(h.bounds,to:nil)
            }
            @MainActor func shelfPoint() throws -> CGPoint {
                let r = try control(.shelf)
                return CGPoint(x:r.midX,y:r.midY)
            }
            try check(session.floating.anchor != nil,"selected text presents floating native actions")
            let area = web.convert(web.bounds,to:nil)
            try await tap(CGPoint(x:area.maxX-40,y:area.minY+25))
            try check(session.selection == nil && session.floating.anchor == nil,"clicking blank paper dismisses tools and card")
            for (zone,x,y) in [("margin",4.0,52.0),("trailing whitespace",area.width - 45,52),("paragraph gap",88,69)] {
                _ = try await select("去纽约")
                try await tap(CGPoint(x:area.minX+x,y:area.maxY-y))
                let clean = try await web.evaluateJavaScript("!document.querySelector('.picked') && getSelection().isCollapsed") as? Bool
                try check(clean == true && session.selection == nil && session.floating.anchor == nil,"\(zone) clears both text and clip")
            }
            // Force a selection across viewports without changing the fixture's word IDs.
            // The first paragraph is offscreen, but the next one is still editable.
            _ = try await web.evaluateJavaScript("""
                (() => {
                    const style=document.createElement('style')
                    style.id='long-passage-test'
                    style.textContent='p{margin-bottom:65vh}body{padding-bottom:125vh}'
                    document.head.append(style)
                    contentEditor.selectAll()
                    window.scrollTo(0,document.querySelectorAll('p')[1].offsetTop-44)
                    window.dispatchEvent(new Event('scroll'))
                })()
                """)
            try await settle()
            let continuationJS = "document.querySelectorAll('p')[1].querySelector('.picked').getClientRects()[0].top"
            var resizedLine = try await web.evaluateJavaScript(continuationJS) as? Double ?? -1
            for attempt in 0..<6 {
                if resizedLine > 0 && abs((session.floating.anchor?.minY ?? -1)-resizedLine) < 1 { break }
                let metrics = try await web.evaluateJavaScript("[innerWidth,innerHeight,scrollY].join(',')") as? String
                log("CONTENT layout \(attempt) viewport \(metrics ?? "?") native \(web.bounds) line \(resizedLine) reported \(String(describing:session.floating.anchor))")
                try await Task.sleep(for:.milliseconds(25))
                resizedLine = try await web.evaluateJavaScript(continuationJS) as? Double ?? -1
            }
            try check(resizedLine > 0 && abs((session.floating.anchor?.minY ?? -1)-resizedLine) < 1,
                      "toolbar follows the selected line when the clip card changes the viewport")
            let acrossPages = try await web.evaluateJavaScript("""
                (() => {
                    const rows=document.querySelectorAll('p')
                    window.scrollTo(0,rows[1].offsetTop-44)
                    window.dispatchEvent(new Event('scroll'))
                    return rows[0].getBoundingClientRect().bottom<0 && rows[1].getBoundingClientRect().top>0
                })()
                """) as? Bool
            try await settle()
            try check(acrossPages == true && session.selection != nil && session.floating.anchor != nil,
                      "floating actions stay with a visible continuation of the selection")
            let line = try await web.evaluateJavaScript(continuationJS) as? Double ?? -1
            try check(line >= 40 && abs((session.floating.anchor?.minY ?? -1)-line) < 1,
                      "continued selection toolbar aligns above the visible line after scrolling")
            try await shot("05-continuation")
            _ = try await web.evaluateJavaScript("""
                window.scrollTo(0,document.documentElement.scrollHeight)
                window.dispatchEvent(new Event('scroll'))
                """)
            try await settle()
            try check(session.selection != nil && session.floating.anchor == nil,
                      "scrolling beyond the entire quote hides floating actions without losing it")
            session.clearSelection()
            _ = try await web.evaluateJavaScript("document.getElementById('long-passage-test').remove();window.scrollTo(0,0)")
            try await settle()
            _ = try await select("我记得满街的灯")
            try await settle()
            try await tap(try toolPoint(save:false))
            for _ in 0..<40 where !(window.firstResponder is CaptionNativeText) { try await Task.sleep(for:.milliseconds(25)) }
            guard let sourceEditor = window.firstResponder as? CaptionNativeText,
                  let row = m.inspectorRows(asset.id).first(where:{ m.sourceCaptionSelection.contains($0.id) }) else {
                throw MCPToolError("Unused source speech did not open the native caption editor")
            }
            try check(m.inspectorSection == .captions && m.captionInspectorSourceID == asset.id &&
                      sourceEditor.string == row.text && row.text.contains("满街") && m.captionSelection.isEmpty && m.project == original,
                      "unused speech opens its own caption, not a timeline occurrence")
            try await shot("06-source-caption")
            sourceEditor.string = row.text.replacingOccurrences(of:"满街",with:"整条街")
            window.makeFirstResponder(nil)
            try await settle()
            try check(m.project.clips == original.clips && m.contentDocument(asset.id).words.map(\.text).joined().contains("整条街") &&
                      !m.contentDocument(nil).words.map(\.text).joined().contains("整条街"),
                      "native source edit corrects the manuscript without writing to a different occurrence")
            m.undo()
            try check(m.project == original, "source correction is one undo")
            m.leaveSource()
            m.mediaSelection = [asset.id]
            m.inspectorSection = .content
            m.refreshContent()
            session.clearSelection()
            try await settle()
            guard let web = m.contentSession.webView else { throw MCPToolError("No source document after correction") }
            for _ in 0..<30 {
                if let md = try? await web.evaluateJavaScript("contentEditor.markdown()") as? String, md.contains("满街") { break }
                try await Task.sleep(for:.milliseconds(30))
            }
            try await tap(try shelfPoint())
            try check(session.shelfOpen && m.contentShelf.isEmpty,"empty cart opens on click")
            try await tap(try shelfPoint())
            try check(!session.shelfOpen,"clicking the cart again dismisses it")
            let trigger = try control(.shelf)
            let pin = CGPoint(x:trigger.maxX+16,y:trigger.midY)
            try await tap(pin)
            try check(session.pinned && session.document.assetID == asset.id,"pin locks the selected asset")
            m.mediaSelection = []
            try await settle()
            try check(session.document.assetID == asset.id,"pinned asset survives clearing media selection")
            try await shot("05-pin")
            let pinnedTrigger = try control(.shelf)
            try await tap(CGPoint(x:pinnedTrigger.maxX+15,y:pinnedTrigger.midY))
            try check(!session.pinned && session.document.assetID == nil,"unpin resumes media selection")
            m.mediaSelection = [asset.id]
            try await settle()
            try await tap(CGPoint(x:trigger.maxX+46,y:trigger.midY))
            try check(session.search,"search button opens a separate search field")
            session.query = "第一次"
            try await settle()
            try check(session.matches == 2 && session.matchIndex == 1 && session.selection == nil,"search highlights without building a selection")
            session.findNext(-1)
            try await settle()
            try check(session.matchIndex == 2 && session.selection == nil,"previous search wraps to last result")
            try await shot("06-search")
            session.findNext(1)
            try await settle()
            try check(session.matchIndex == 1,"next search wraps to first result")
            session.search = false
            try await settle()
            // Route the text gesture only to WebKit, never to the macOS drag
            // manager. The two paths cover a native Range and collapsed selection.
            for withRange in [true,false] {
                _ = try await web.evaluateJavaScript("""
                    ((nativeRange) => {
                    const p = document.querySelectorAll("p")[1], r = document.createRange()
                    r.setStartAfter(p.querySelector(".meta"))
                    r.setEnd(p,p.childNodes.length)
                    const rect = r.getBoundingClientRect()
                    function mouse(type,x){
                      p.dispatchEvent(new MouseEvent(type,{bubbles:true,view:window,button:0,
                        buttons:type==="mouseup"?0:1,clientX:x,clientY:rect.top+rect.height/2}))
                    }
                    mouse("mousedown",rect.left+2)
                    mouse("mousemove",rect.right-3)
                    getSelection().removeAllRanges()
                    if(nativeRange)getSelection().addRange(r)
                    mouse("mouseup",rect.right-3)
                    })(\(withRange))
                    """)
                try await settle()
                try check(session.selection?.text == "我记得满街的灯。" && session.floating.anchor != nil,
                          withRange ? "DOM text range selects the exact quote with floating tools" :
                                      "collapsed WebKit selection recovers the original drag endpoints")
                if withRange { session.clearSelection(); try await settle() }
            }
            let film = pictures != nil && CommandLine.arguments.contains("--shelf-motion")
            var movie = "file,x,y,frames,pressed\n"
            @MainActor func record(_ name:String,_ point:CGPoint,_ frames:Int,pressed:Bool = false) {
                if film { movie += "\(name),\(point.x),\(point.y),\(frames),\(pressed ? 1 : 0)\n" }
            }
            @MainActor func recordDrag(_ name:String,_ a:CGPoint,_ b:CGPoint,_ count:Int) async throws {
                guard film else { try await drag(a,b); return }
                try send(.leftMouseDown,a)
                for i in 1...count {
                    let file = name + String(format:"-%03d",i)
                    let t = CGFloat(i)/CGFloat(count), f = t*t*(3-2*t)
                    let p = CGPoint(x:a.x+(b.x-a.x)*f,y:a.y+(b.y-a.y)*f)
                    try send(.leftMouseDragged,p)
                    try await Task.sleep(for:.milliseconds(28))
                    try await shot(file)
                    record(file,p,1,pressed:true)
                }
                try await settle()
            }
            try await shot("07-quote")
            record("07-quote",try toolPoint(save:true),24)
            try await tap(try toolPoint(save:true))
            try check(m.contentShelf.count == 1 && m.contentShelf[0].selection.start == 4 &&
                      session.selection == nil && m.project == original,"cart action saves an asset quote and clears only the selection")
            try await shot("08-badge")
            record("08-badge",try shelfPoint(),16)
            m.mediaSelection = []
            try await settle()
            _ = try await select("第一次去纽约")
            try await settle()
            if film { try await shot("08-next"); record("08-next",try toolPoint(save:true),23) }
            try await tap(try toolPoint(save:true))
            if film { try await shot("08-two"); record("08-two",try shelfPoint(),16) }
            try check(m.contentShelf.count == 2 && m.contentShelf[1].slot == m.book.current.slot,
                      "cart combines asset and edited timeline quotes")
            try await tap(try shelfPoint())
            try await settle()
            try check(session.shelfOpen && session.floating.list != nil,"cart opens with reorderable rows")
            let order = m.contentShelf
            let sourceRow = try control(.row(order[0].id))
            let timelineRow = try control(.row(order[1].id))
            let begin = CGPoint(x:timelineRow.minX+65,y:timelineRow.midY)
            let before = CGPoint(x:sourceRow.midX,y:sourceRow.maxY-4)
            try await shot("09-shelf")
            record("09-shelf",begin,21)
            try await drag(begin,before)
            let cancelledSort = KeyCommands.route(esc,m,in:window)
            try send(.leftMouseUp,before)
            try check(cancelledSort && session.floating.insertion == nil && m.contentShelf == order &&
                      session.shelfOpen && m.project == original,"Escape during reorder preserves list and timeline")
            try await recordDrag("sort",begin,before,16)
            try check(session.floating.insertion == 0 && canvas.ghosts.isEmpty && m.contentShelf == order,
                      "row drag previews insertion without modifying order")
            try await shot("10-reorder")
            record("10-reorder",before,8,pressed:true)
            try send(.leftMouseUp,before)
            try await settle()
            try check(m.contentShelf == Array(order.reversed()) && session.shelfOpen && m.project == original,"row reorder commits on mouse up only")
            try await shot("11-order")
            let moved = try control(.row(order[0].id))
            let rowOrigin = CGPoint(x:moved.midX,y:moved.midY)
            record("11-order",rowOrigin,19)
            try await recordDrag("one",rowOrigin,target,23)
            if film { try await shot("11-one"); record("11-one",target,10,pressed:true) }
            try check(pair(canvas.ghosts,start:4.4,source:4,length:2),"dragging one row previews only its media")
            try send(.leftMouseUp,target)
            try await settle()
            try check(pair(Array(m.project.clips.dropFirst(2)),start:4.4,source:4,length:2) &&
                      !session.shelfOpen && m.contentShelf.count == 2,"single row inserts once and retains shelf")
            if film { try await shot("11-landed"); record("11-landed",target,19) }
            m.undo()
            try await settle()
            if film { try await shot("11-cart"); record("11-cart",try shelfPoint(),22) }
            try await recordDrag("all",try shelfPoint(),target,26)
            try check(canvas.ghosts.count == 4 && feedback.clip?.canDrop == true && !session.shelfOpen,"dragging cart previews all passages without opening")
            try await shot("12-all")
            record("12-all",target,13,pressed:true)
            try send(.leftMouseUp,target)
            try await settle()
            let added = Array(m.project.clips.dropFirst(2))
            try check(added.count == 4 && pair(Array(added.prefix(2)),start:4.4,source:0.4,length:1.6) &&
                      pair(Array(added.suffix(2)),start:6,source:4,length:2) && added[0].linkID != added[2].linkID,
                      "whole cart inserts in the reordered sequence with distinct A/V pairs")
            try await shot("13-assembled")
            record("13-assembled",target,34)
            if film, let pictures {
                try movie.write(to:pictures.appendingPathComponent("shelf.csv"),atomically:true,encoding:.utf8)
            }
            m.undo()
            try await settle()
            try check(m.project == original && m.contentShelf.count == 2,"one undo restores timeline without losing saved quotes")
            let usable = m.contentShelf
            let missing = ContentShelfItem(selection:ContentSelection(assetID:UUID(),start:0,end:1),slot:nil)
            let mixed = [usable[0],missing,usable[1]]
            m.setContentShelf(mixed)
            try await settle()
            try check(m.readPassages(mixed).map(\.available) == [true,false,true] &&
                      (try? m.contentParts(mixed)) == nil,"a missing source is isolated, programmatic batch remains atomic")
            try await drag(try shelfPoint(),target)
            try check(canvas.ghosts.count == 4 && feedback.clip?.canDrop == true && feedback.clip?.text.contains("2/3") == true,
                      "mixed cart announces 2/3 before release and previews both usable pairs")
            try await shot("14-available")
            try send(.leftMouseUp,target)
            try await settle()
            try check(m.project.clips.count == original.clips.count+4 && m.contentShelf == mixed &&
                      !m.contentSession.message.isEmpty,"one broken item never blocks or silently deletes usable passages")
            m.undo()
            m.setContentShelf([missing])
            try await settle()
            try await drag(try shelfPoint(),target)
            try check(canvas.ghosts.isEmpty && feedback.clip?.canDrop != true,"fully unavailable shelf cannot insert stale footage")
            try send(.leftMouseUp,target)
            try await settle()
            try check(m.project == original && session.shelfOpen && m.contentShelf == [missing],"blocked drag reveals the missing source with no edits")
            try await shot("15-unavailable")
            @MainActor func action(_ key:String) async throws {
                guard let r = MagicAnchors.rect("shelf."+key) else { throw MCPToolError("Missing cart action "+key) }
                try await tap(CGPoint(x:r.midX,y:r.midY))
                try await settle()
            }
            m.setContentShelf(mixed)
            try await settle()
            try await shot("16-mixed")
            try await action("unavailable")
            try check(m.contentShelf == usable && m.project == original,"remove unavailable keeps good items in order")
            try await action("undo")
            try check(m.contentShelf == mixed,"undo removes nothing from the previous list")
            try await action("clear")
            try check(m.contentShelf.isEmpty && session.shelfOpen && m.project == original,"clear changes only the saved list")
            try await action("undo")
            try check(m.contentShelf == mixed,"undo clear restores the full list")
            session.shelfOpen = false
            m.setContentShelf(usable)
            try await settle()
            try await drag(try shelfPoint(),target)
            let aborted = KeyCommands.route(esc,m,in:window)
            try send(.leftMouseUp,target)
            try check(aborted && canvas.ghosts.isEmpty && m.project == original && !session.shelfOpen,"Escape aborts whole-cart drag")
            try await checkShelfFile(m,temporary:temporary,host:host)
            let saved = m.contentShelf
            let previousSlot = m.book.current.slot
            m.addTimeline()
            try await settle()
            m.inspectorSection = .content
            m.setView(pps:100,scrollX:0)
            try await settle()
            try check(m.project.clips.isEmpty && session.document.words.isEmpty && m.contentShelf == saved,
                      "empty sibling timeline keeps the project cart")
            try await drag(try shelfPoint(),target)
            try check(canvas.ghosts.count == 4 && feedback.clip?.canDrop == true,
                      "empty destination previews the original timeline and pool selections together")
            try send(.leftMouseUp,target)
            try await settle()
            let borrowed = m.project.clips
            try check(borrowed.count == 4 && pair(Array(borrowed.prefix(2)),start:4.4,source:0.4,length:1.6) &&
                      pair(Array(borrowed.suffix(2)),start:6,source:4,length:2) &&
                      borrowed.allSatisfy { m.project.track($0.trackID) != nil },
                      "sibling drop keeps source timing and resolves destination tracks")
            try await shot("15-sibling")
            m.undo()
            try await settle()
            try check(m.project.clips.isEmpty && m.contentShelf == saved,"sibling undo leaves the shelf available")
            m.switchTimeline(previousSlot)
            m.inspectorSection = .content
            try await settle()
            try check(m.project == original,"using a parked timeline quotation never edits its source")
            _ = try await select("第一次去纽约")
            try await settle()
            try await tap(try toolPoint(save:true))
            try await settle()
            try check(m.contentShelf == saved && session.shelfOpen,"same anchored passage is not saved twice")
            let top = try control(.row(saved[0].id))
            try await tap(CGPoint(x:top.maxX+15,y:top.midY))
            try check(m.contentShelf == [saved[1]] && m.project == original,"remove affects only that cart item")
            try check(KeyCommands.route(esc,m,in:window) && !session.shelfOpen,"Escape closes the cart")
            try await settle()
            _ = try await select("第一次去纽约")
            try await settle()
            try await tap(try toolPoint(save:false))
            try await settle()
            guard let block = m.captionBlocks.first else { throw MCPToolError("Missing caption to edit") }
            try check(m.inspectorSection == .captions && m.captionSelection == [block.id] &&
                      abs(m.playhead-block.start) < 0.05 && m.project == original,
                      "pencil jumps to the corresponding original caption without an edit")
            // SwiftUI mounts the table before AppKit can focus its text view.
            // Observe the handoff, never force focus on behalf of the application.
            for attempt in 0..<20 where (window.firstResponder as? CaptionNativeText)?.string != block.text {
                if attempt == 0 || attempt == 19 {
                    log("CONTENT pending caption focus \(String(describing:window.firstResponder.map { type(of:$0) })), request \(m.captionEditRequest == block.id), cells \(descendants(host,CaptionNativeText.self).count)")
                }
                try await Task.sleep(for:.milliseconds(25))
            }
            try check((window.firstResponder as? CaptionNativeText)?.string == block.text,
                      "caption editor takes input at the matched block")
            try await shot("14-caption")
            m.inspectorSection = .content
            m.mediaSelection = [asset.id]
            try await settle()
            _ = try await select("我记得满街的灯")
            try await settle()
            let doc = session.document
            var many:[ContentShelfItem] = []
            for a in doc.words.indices {
                for b in (a+1)...doc.words.count { many.append(m.contentItem(ContentSelection(doc,a..<b))) }
            }
            m.setContentShelf(many)
            try await tap(try shelfPoint())
            try await settle()
            guard let list = session.floating.list, many.count > 8 else { throw MCPToolError("Missing long shelf") }
            let visible = list.convert(list.visibleRect,to:nil)
            let firstRow = try control(.row(many[0].id))
            try await shot("16-long")
            let lower = CGPoint(x:firstRow.midX,y:visible.minY+4)
            try await drag(CGPoint(x:firstRow.midX,y:firstRow.midY),lower)
            for _ in 0..<28 {
                if session.floating.insertion == many.count { break }
                try await Task.sleep(for:.milliseconds(55))
            }
            try await shot("17-edge")
            try send(.leftMouseUp,lower)
            try await settle()
            try check(m.contentShelf.last == many[0] && m.project == original,"dragging at the lower edge scrolls to the last passage")
            let lastRow = try control(.row(many[0].id))
            let higher = CGPoint(x:lastRow.midX,y:visible.maxY-4)
            try await drag(CGPoint(x:lastRow.midX,y:lastRow.midY),higher)
            for _ in 0..<28 {
                if session.floating.insertion == 0 { break }
                try await Task.sleep(for:.milliseconds(55))
            }
            try send(.leftMouseUp,higher)
            try await settle()
            try check(m.contentShelf == many && m.project == original,"dragging at the upper edge restores the original order")
            session.shelfOpen = false
            m.setContentShelf(saved)
            try await settle()
            if actions.contains("draft") {
                try await click("draft")
                try check(m.project == original && m.interview.draft != nil && m.agentPanelOpen,
                          "draft click collects the quote without appending")
            }
            TestRuntime.verify()
            log("CONTENT CARD PASS")
        }
    }
    /// Save/load, stale anchors, timeline remapping and collision checks use
    /// independent values. Never put an alert or a live project in the fixture.
    static func checkShelfFile(_ m:EditorModel,temporary:URL,host:NSView) async throws {
        func check(_ ok:Bool,_ label:String) throws {
            TestRuntime.verify()
            guard ok else { throw MCPToolError(label) }
            log("CONTENT pass \(label)")
        }
        let shelf = m.contentShelf
        let saved = temporary.appendingPathComponent("shelf.room")
        m.saveForTest(to:saved)
        let d = try JSONDecoder().decode(SavedDocument.self,from:Data(contentsOf:saved))
        let restored = EditorModel(slot:UUID().uuidString,background:true)
        defer { restored.forgetSlot() }
        restored.load(d.project,url:nil,library:d.library,edits:d.edits)
        try check(restored.contentShelf == shelf,"save and reopen preserve cart order, sources and time anchors")
        let parts = try restored.contentParts(shelf)
        let edit = try ContentEdit(restored.project,parts:parts,at:1)
        var cut = restored.project
        edit.apply(to:&cut)
        try check(edit.ripple && abs(edit.duration-3.6)<0.00001 && abs(cut.duration-6.6)<0.00001 &&
                  cut.clips.count == 8 && cut.clips.filter { abs($0.start - 4.6)<0.00001 }.count == 2,
                  "all excerpts read the initial timeline and ripple its tail once")
        var locked = restored.project
        locked.audioTracks[0].locked = true
        try check((try? ContentEdit(locked,parts:parts,at:1)) == nil,"one locked piece rejects a whole batch")
        var translation = CaptionTrack()
        translation.purpose = .translation
        translation.language = "en"
        let repeated = try ContentEdit(restored.project,parts:[parts[0]],at:4)
        restored.mutate { p in
            p.captionAlternates = [translation]
            repeated.apply(to:&p)
        }
        restored.selectCaptionTrack(translation.id)
        restored.inspectorSection = .content
        restored.seek(to:4.2)
        let transcript = restored.contentDocument(d.project.assets.first?.id)
        guard transcript.words.count >= 2, let track = restored.project.captions else { throw MCPToolError("Repeated speech missing") }
        restored.contentSession.load(transcript,select:ContentSelection(transcript,0..<2))
        restored.editContentCaption()
        let rows = restored.blocks(on:track.id)
        try check(restored.captionInspectorSourceID == transcript.assetID && restored.captionSelection.isEmpty &&
                  restored.sourceCaptionSelection.contains(restored.captionEditRequest ?? "") && rows.count == 2,
                  "source corrections never target whichever repeated occurrence is closer")
        restored.showTimelineCaptions()
        let timeline = restored.contentDocument(nil)
        guard let second = timeline.words.firstIndex(where:{$0.start >= 4}) else { throw MCPToolError("Second occurrence missing") }
        restored.contentSession.load(timeline,select:ContentSelection(timeline,second..<timeline.words.count))
        restored.editContentCaption()
        try check(restored.currentCaptionTrack?.id == track.id &&
                  restored.captionEditRequest == rows[1].id && restored.captionSelection == [rows[1].id],
                  "timeline quote opens its exact original occurrence even from translation mode")
        // SwiftUI can deliver rows while the native table is still detached.
        // Give that update a full turn, then attach it without a second update.
        do {
            let coordinator = CaptionTable.Coordinator(restored, CaptionReading())
            let table = coordinator.makeScroll()
            table.frame = NSRect(x:0,y:0,width:320,height:120)
            defer { coordinator.finish(); table.removeFromSuperview() }
            coordinator.apply(rows,filtering:false)
            try await Task.sleep(for:.milliseconds(50))
            try check(restored.captionEditRequest == rows[1].id, "pending edit survives a detached caption table")
            host.addSubview(table)
            table.layoutSubtreeIfNeeded()
            for _ in 0..<20 where restored.captionEditRequest != nil {
                try await Task.sleep(for:.milliseconds(20))
            }
            let active = host.window?.firstResponder as? CaptionNativeText
            try check(restored.captionEditRequest == nil && (active?.superview as? CaptionNativeCell)?.rowID == rows[1].id,
                      "attached caption editor focuses the requested occurrence")
        }
        restored.inspectorSection = .content
        let edited = restored.contentDocument(nil)
        restored.contentSession.load(edited,select:ContentSelection(edited,edited.whole))
        restored.editContentCaption()
        try check(restored.captionEditRequest == rows[0].id && restored.captionSelection == [rows[0].id],
                  "a multi-caption selection edits its first matching clip, not a later repeated quote")
        restored.captionEditRequest = nil
        restored.inspectorSection = .content
        restored.mutate { $0.captions?.frozen = true }
        restored.contentSession.load(edited,select:ContentSelection(edited,edited.whole))
        restored.editContentCaption()
        try check(restored.captionEditRequest == nil && restored.inspectorSection == .content &&
                  !restored.contentSession.message.isEmpty,"locked original does not open the wrong language")
        restored.load(d.project,url:nil,library:d.library,edits:d.edits)
        restored.mutate { p in
            for i in p.clips.indices { p.clips[i].start += 4 }
        }
        let moved = try restored.contentParts(shelf)
        try check(abs(moved[0].selection.start-4.4) < 0.0001 && moved[1].selection.start == 4,
                  "only the edited quote follows a shifted timeline clip")
        restored.mutate { $0.clips = [] }
        let before = restored.project
        try check(!restored.insertContent(shelf,at:0) && before == restored.project && restored.contentShelf == shelf,
                  "one stale reference cannot partially insert the remaining passages")
        restored.load(Project(),url:nil)
        try check(restored.contentShelf.isEmpty,"a different library never inherits the cart")
    }
}
