import AppKit
import WebKit

extension SelfTest {
    static func checkParagraphModel(_ model:EditorModel,asset:MediaAsset,source:ContentDocument,timeline:ContentDocument) throws {
        func check(_ ok:Bool,_ description:String) throws {
            guard ok else { throw MCPToolError(description) }
            log("CONTENT pass \(description)")
        }
        let base = model.project
        let quote = ContentSelection(source,0..<2)
        var p = base
        try check(source.setBreak(.paragraph,word:1,offset:0,in:&p),"split a source paragraph between words")
        let split = model.contentDocument(asset.id,project:p)
        let range = try quote.checked(in:split)
        try check(split.words[1].paragraph == 1 && split.words[2].paragraph == 2 &&
                  split.words.map(\.id) == source.words.map(\.id) && range == 0..<2 &&
                  split.copyText(range) == "第一次\n去纽约。" && split.text(range) == quote.text &&
                  model.contentDocument(nil,project:p).words == timeline.words,
                  "manual source paragraphs keep clip anchors and leave timeline text alone")
        try split.format(1..<2,"quote",in:&p)
        let styled = model.contentDocument(asset.id,project:p)
        try check(styled.words[0].marks.isEmpty && styled.words[1].marks == ["quote"],"block formatting respects an explicit paragraph")
        try styled.format(1..<2,"clear",in:&p)
        let loaded = try JSONDecoder().decode(Project.self,from:JSONEncoder().encode(p))
        try check(model.contentDocument(asset.id,project:loaded).words == split.words,"format reset and .room coding keep the new line")
        try check(split.setBreak(.join,word:1,offset:0,in:&p) && p == base,"joining a manual paragraph restores the original project")
        try check(source.setBreak(.join,word:2,offset:0,in:&p) &&
                  model.contentDocument(asset.id,project:p).words[2].paragraph == 0,"a user can join an automatic paragraph")
        var shared = Project()
        shared.usePool(of:p)
        try check(shared.sourceBreaks == p.sourceBreaks && shared.timelineBreaks == nil,"source paragraphs belong to the shared library")
        p = base
        try check(timeline.setBreak(.line,word:0,offset:1,in:&p) && p.timelineBreaks != nil &&
                  model.contentDocument(asset.id,project:p).words == source.words &&
                  p.clips == base.clips && p.captions == base.captions && p.captionSplits == base.captionSplits,
                  "a timeline line break never writes to speech, timing or subtitles")
        var multi = base
        try check(source.setBreak(.line,word:1,offset:1,in:&multi) && source.setBreak(.paragraph,word:1,offset:2,in:&multi),
                  "multiple layout decisions can share one time anchor")
        let multiple = model.contentDocument(asset.id,project:multi)
        try check(multiple.copyText(0..<2) == "第一次去\n纽\n约。" && multiple.words[1].lastParagraph == 1 &&
                  multiple.words[2].paragraph == 2 && multiple.text(0..<2) == quote.text,
                  "plain text follows visual breaks, clip references keep the spoken words")
        var unicode = source
        unicode.words[0].text = "家👨‍👩‍👧‍👦庭"
        try check(!unicode.setBreak(.paragraph,word:0,offset:0,in:&p) &&
                  !unicode.setBreak(.paragraph,word:0,offset:2,in:&p) &&
                  !unicode.setBreak(.line,word:0,offset:3,in:&p) &&
                  !unicode.setBreak(.line,word:0,offset:999,in:&p) &&
                  !unicode.setBreak(.line,word:-1,offset:0,in:&p),"breaks do not split a grapheme or accept invalid offsets")
    }
}

extension SelfTest {
    /// Isolated WKWebView and native responder chain. Never send keys to NSApp.
    static func checkParagraphEditor(_ m:EditorModel,web:WKWebView,window:NSWindow,original:String,dir:URL) async throws {
        let session = m.contentSession, before = m.project, pinned = m.contentSession.pinned
        guard let asset = session.document.assetID else { throw MCPToolError("Missing source manuscript") }
        func check(_ ok:Bool,_ description:String) throws {
            TestRuntime.verify()
            guard ok else { throw MCPToolError(description) }
            log("CONTENT pass \(description)")
        }
        func settle() async throws { try await Task.sleep(for:.milliseconds(145)) }
        @MainActor func script(_ js:String) async throws -> String {
            try await web.evaluateJavaScript(js) as? String ?? ""
        }
        @MainActor func md() async throws -> String { try await script("contentEditor.markdown()") }
        @MainActor func click(_ string:String,after count:Int) async throws {
            let result = try await evaluateFixture(web,"""
                const tree=document.createTreeWalker(document.querySelector('.ProseMirror'),NodeFilter.SHOW_TEXT)
                for(let node=tree.nextNode();node;node=tree.nextNode()){
                    const index=node.data.indexOf(string)
                    if(index<0)continue
                    const range=new Range()
                    range.setStart(node,index+count-1)
                    range.setEnd(node,index+count)
                    const rect=range.getBoundingClientRect(), el=node.parentElement
                    getSelection().removeAllRanges()
                    for(const type of ['mousedown','mouseup'])el.dispatchEvent(new MouseEvent(type,{
                      view:window,bubbles:true,button:0,clientX:rect.right-1,clientY:rect.top+rect.height/2
                    }))
                    return !document.getElementById('caret').hidden
                }
                return false
                """,["string":string,"count":count])
            try await settle()
            try check(result as? Bool == true,"click places a visible caret after \(count) characters in \(string)")
        }
        @MainActor func key(_ code:UInt16,_ flags:NSEvent.ModifierFlags = [],_ text:String="\r") async throws {
            guard let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,timestamp:CACurrentMediaTime(),
                      windowNumber:window.windowNumber,context:nil,characters:text,charactersIgnoringModifiers:text,isARepeat:false,keyCode:code),
                  KeyCommands.route(event,m,in:window) else { throw MCPToolError("Break routing \(code)") }
            try await settle()
        }
        @MainActor func capture(_ name:String) async throws {
            guard let folder = ProcessInfo.processInfo.environment["EDITROOM_TEST_CARD"] else { return }
            let output = URL(fileURLWithPath:folder)
            try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
            guard let host = window.contentView else { throw MCPToolError("Missing inspector") }
            let frame = WebFrame(frame:web.bounds)
            frame.page = try await web.takeSnapshot(configuration:nil)
            web.addSubview(frame)
            defer { frame.removeFromSuperview() }
            try studioFrame(host,output.appendingPathComponent(name+".jpg"))
        }
        guard window.makeFirstResponder(web) else { throw MCPToolError("Content focus") }
        session.clearSelection()
        try await settle()
        try await click("第一次",after:3)
        try await capture("line-01")
        try await key(36)
        let split = try await md()
        try check(split.contains("第一次\n\n去纽约。") && m.project.clips == before.clips &&
                  m.project.captions == before.captions && session.selection == nil,"Return starts a new content paragraph without editing subtitles or footage")
        try await capture("line-02")
        let stamp = m.cutStamp
        try await key(36)
        try check(try await md() == split && stamp == m.cutStamp,"repeated Return at a boundary cannot create empty speech or a phantom undo")
        let saved = dir.appendingPathComponent("content-return.room")
        m.saveForTest(to:saved)
        let roundtrip = try JSONDecoder().decode(SavedDocument.self,from:Data(contentsOf:saved))
        try check(m.contentDocument(asset,project:roundtrip.project).words == session.document.words,"reopen preserves layout and original word times")
        let reopened = EditorModel(slot:UUID().uuidString, background:true)
        reopened.open(url:saved)
        try check(reopened.contentDocument(asset).words == session.document.words &&
                  reopened.project.clips == before.clips,"opening the saved room in a fresh editor restores the same manuscript")
        reopened.forgetSlot()
        try await settle() // Save As changes the project identity and reloads the inspector.
        try await key(51)
        let joined = try await md()
        try check(joined == original && m.project == before,"Backspace joins the new paragraph")
        try await key(6,.command,"z")
        try check(try await md() == split,"Command-Z restores the line")
        try await key(6,[.shift,.command],"z")
        try check(try await md() == original,"Command-Shift-Z rejoins the line")
        try await click("满街",after:1)
        try await key(36,.shift)
        let soft = try await md()
        try check(soft.contains("满\\\n街") && soft.contains("**") && !soft.contains("满\n\n街"),"Shift-Return wraps a styled word without an extra timestamp")
        try await capture("line-03")
        _ = try await script("contentEditor.find('满街')")
        try await settle()
        try check(session.selection?.text == "满街的灯。" && session.selection?.start == 5,"search across a line break keeps the media interval")
        m.undo()
        session.clearSelection()
        try await settle()
        _ = try await script("contentEditor.find('第一次')")
        try await settle()
        try await key(36)
        try check(try await md() == split && session.selection == nil,"Return after a selected quote keeps every word")
        m.undo()
        try await settle()
        try await click("去纽约",after:1)
        _ = try await script("document.dispatchEvent(new CompositionEvent('compositionstart'))")
        try await key(36)
        _ = try await script("document.dispatchEvent(new CompositionEvent('compositionend'))")
        try check(m.project == before,"confirming an input method composition cannot insert a break")
        try await key(76)
        try check(try await md().contains("去\n\n纽约。"),"keypad Enter can split inside a recognition token")
        try await key(123)
        try await key(117)
        try check(try await md() == original && m.project == before,"forward Delete joins from the preceding line")
        try await key(51)
        try check(m.project == before,"Backspace inside protected words cannot delete speech")
        session.message = ""
        // The very same phrase is also on the timeline. Verify that the
        // document switch retires the prior caret and scopes the next edit.
        try await click("我记得",after:1)
        let oldTicket = session.ticket
        if m.sourceReviewID != nil { m.finishSourceReview() }
        session.pinned = false
        m.mediaSelection = []
        m.refreshContent()
        try await settle()
        try check(session.document.assetID == nil && !session.caretActive,"switching documents retires the source caret")
        _ = window.makeFirstResponder(web)
        try await click("第一次",after:3)
        try await evaluateFixture(web,"contentEditor.key('Enter',false,old)",["old":oldTicket])
        try await settle()
        try check(m.project == before,"a delayed Return from the previous document is ignored")
        let timeline = try await md()
        try await key(36)
        try check(try await md().contains("第一次\n\n去纽约。") && m.project.timelineBreaks != nil &&
                  m.project.sourceBreaks == nil && before.clips == m.project.clips &&
                  before.captions == m.project.captions && before.captionSplits == m.project.captionSplits &&
                  m.contentDocument(asset).words == m.contentDocument(asset,project:before).words,
                  "timeline Return leaves the source document and captions intact")
        try await capture("line-04")
        try await key(6,.command,"z")
        try check(try await md() == timeline && m.project == before,"undo only the timeline paragraph")
        _ = try await script("contentEditor.clear()")
        m.mediaSelection = [asset]
        m.refreshContent()
        session.pinned = pinned
        try await settle()
    }
}
