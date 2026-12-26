import AppKit
import SwiftUI
import WebKit

extension SelfTest {
    /// Pass a disposable, >= 10s movie with audio. No project or ASR service is needed.
    static func checkContent(_ movie: URL) async throws {
        func check(_ value: Bool, _ name: String) throws {
            if !value { throw MCPToolError(name) }
            log("CONTENT pass \(name)")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("采访.mp4")
        try FileManager.default.copyItem(at: movie, to: url)
        let model = EditorModel(slot: UUID().uuidString, background: true)
        guard let a = await model.media.importFile(url), a.hasAudio, a.duration >= 10 else { throw MCPToolError("fixture") }
        let words = [
            Transcript.Word(start: 0.4, end: 1.0, text: "第一次"),
            .init(start: 1, end: 2, text: "去纽约。"),
            .init(start: 4, end: 5, text: "我记得"),
            .init(start: 5, end: 6, text: "满街的灯。"),
            .init(start: 8, end: 9, text: "第一次")
        ]
        let transcript = Transcript(words: words, language: "zh")
        Transcripts.shared.install(transcript, for: url)
        var p = Project()
        p.fps = 25
        p.assets = [a]
        let link = UUID()
        p.clips = [
            Clip(trackID: p.videoTracks[0].id, kind: .video, assetID: a.id, start: 0, duration: 3, linkID: link),
            Clip(trackID: p.audioTracks[0].id, kind: .audio, assetID: a.id, start: 0, duration: 3, linkID: link)
        ]
        p.addCaptions([p.clips[1].id])
        model.mutate { $0 = p }
        let doc = model.contentDocument(a.id)
        try check(doc.words.count == 5 && doc.words[0].uses == [0.4] && doc.words[2].uses.isEmpty, "partial usage and linked deduplication")
        var changed = p
        changed.clips[1].speed = 2
        changed.clips[0].speed = 2
        var repeated = changed.clips[1]
        repeated.id = UUID(); repeated.start = 4
        changed.clips.append(repeated)
        let used = model.contentDocument(a.id,project:changed)
        try check(used.words[0].uses == [0.2,4.2], "retimed and repeated occurrences")
        changed.audioTracks[0].muted = true
        try check(model.contentDocument(nil,project:changed).words.isEmpty, "muted tracks omitted")
        let script = model.contentDocument(nil)
        try check(script.text(script.whole) == "第一次去纽约。", "timeline speech")
        guard let block = model.captionBlocks.first else { throw MCPToolError("missing subtitle") }
        model.setCaptionText(block, to: "第一次到上海。")
        let fixed = model.contentDocument(nil)
        let corrected = model.contentDocument(a.id)
        try check(fixed.text(fixed.whole).contains("上海") && corrected.text(corrected.whole).contains("第一次到上海。") &&
                  corrected.words.suffix(3).map(\.text) == doc.words.suffix(3).map(\.text) &&
                  model.contentTranscript(a)?.words == transcript.words,
                  "timeline correction updates the source manuscript, raw recognition and unused words unchanged")
        model.undo()
        try check(model.contentDocument(nil).text(script.whole) == "第一次去纽约。" &&
                  model.contentDocument(a.id).text(doc.whole) == doc.text(doc.whole),
                  "caption undo restores both timeline and source")
        try checkParagraphModel(model, asset:a, source:doc, timeline:script)
        let sample = ContentSelection(doc,2..<4)
        let copy = try ContentEdit(p,selection:ContentSelection(script,script.whole),at:3)
        try check(copy.clips.count == 2 && copy.clips[0].linkID != link && copy.clips[0].linkID == copy.clips[1].linkID, "copy edited span with fresh linked IDs")
        let insert = try ContentEdit(p,selection:sample,at:1)
        changed = p
        insert.apply(to:&changed)
        try check(insert.ripple && changed.clips.count == 6 && changed.duration == 5, "split and ripple without overwriting")
        changed = p
        changed.videoTracks[0].locked = true
        try check((try? ContentEdit(changed,selection:sample,at:1)) == nil, "locked tracks protected")
        try check(model.insertContent(sample,at:p.duration) && model.project.duration == 5, "UI append")
        model.undo()
        try check(model.project == p, "single undo")
        model.mediaSelection = [a.id]
        model.refreshContent()
        model.contentSession.choose(2..<4)
        model.formatContent("bold")
        let room = dir.appendingPathComponent("文稿.room")
        model.saveForTest(to:room)
        let reopened = try JSONDecoder().decode(SavedDocument.self, from:Data(contentsOf:room)).project
        try check(reopened.contentStyles?[sample.first] == ["bold"] && reopened.clips == p.clips, "save and reopen independent formatting")
        let draft = MCPDraft.open(model.project,model:model)
        defer { draft.close() }
        func call(_ name:String, _ args:[String:Any]) async throws -> [String:Any] {
            let result = try await MCPTools.call(name,args,model:model,client:nil,draft:draft)
            guard let string = result.first?["text"] as? String,
                  let parsed = try JSONSerialization.jsonObject(with:Data(string.utf8)) as? [String:Any] else { throw MCPToolError(name) }
            return parsed
        }
        let span = ["first":sample.first,"last":sample.last,"source":a.id.uuidString]
        let found = try await call("search_content",["source":a.id.uuidString,"query":"第一次","usage":"unused"])
        try check(found["total"] as? Int == 1, "MCP finds only unused repeat")
        _ = try await call("select_content",span)
        let current = try await call("get_content_selection",[:])
        try check(current["text"] as? String == sample.text, "MCP selects exact phrase")
        let plan = try await call("plan_content_edit",span)
        _ = try await call("format_content",span.merging(["style":"highlight"]) { a,_ in a })
        let stale = try? await call("apply_content_edit",["confirm":true,"plan_id":plan["plan_id"]!])
        try check(stale == nil && draft.project.contentStyles?[sample.first]?.contains("highlight") == true, "stale plan rejected after formatting")
        let fresh = try await call("plan_content_edit",span)
        _ = try await call("apply_content_edit",["confirm":true,"plan_id":fresh["plan_id"]!])
        try check(draft.project.duration == 5 && model.project.duration == 3, "draft isolation and insert")
        draft.undo()
        try check(draft.project.duration == 3, "draft undo")

        var multi = p
        let sound = MediaAsset(path: url.path, name: "外录", kind: .audio, duration: 12, width: 0, height: 0, fps: 25, hasAudio: true)
        multi.assets.append(sound)
        multi.clips[1].assetID = sound.id
        multi.clips[1].linkID = nil
        multi.clips[1].captionTake = CaptionTake(id:UUID(), words:Array(words.prefix(2)))
        let projection = ContentDocument(multi, assetID: nil) { _ in nil }
        let subset = ContentDocument(multi, assetID: sound.id) { _ in nil }
        try check(subset.partialSource && subset.words.count == 2, "partial mix identifies source take")
        let multiCopy = try ContentEdit(multi,selection:ContentSelection(projection,projection.whole),at:3)
        try check(Set(multiCopy.clips.compactMap(\.assetID)) == Set([a.id,sound.id]), "camera and external recorder preserved")
        let silent = ContentDocument(multi, assetID: a.id) { _ in nil }
        try check(silent.words.isEmpty, "external recording not assigned to camera")
        let host = NSHostingView(rootView: InspectorView(model:model).preferredColorScheme(.dark).frame(width:400,height:610))
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:400,height:610),styleMask:.borderless,backing:.buffered,defer:false)
        window.contentView = host
        window.appearance = NSAppearance(named:.darkAqua)
        TestRuntime.mount(window)
        defer { window.orderOut(nil) }
        var printed = ""
        for _ in 0..<80 {
            try await Task.sleep(for:.milliseconds(100))
            if let web = model.contentSession.webView,
               let text = try? await web.evaluateJavaScript("contentEditor.markdown()") as? String, text.contains("满街") {
                printed = text; break
            }
        }
        try check(printed.contains("**我记得满街的灯。**"),"local WKWebView ProseMirror and Markdown")
        if let web = model.contentSession.webView {
            if TestRuntime.background {
                try await checkParagraphEditor(model, web:web, window:window, original:printed, dir:dir)
            }
            _ = try await web.evaluateJavaScript("contentEditor.find('去纽约')")
            try await Task.sleep(for:.milliseconds(180))
            try check(model.contentSession.selection?.text == "去纽约。","WebKit selection bridge")
            if let path = ProcessInfo.processInfo.environment["EDITROOM_TEST_SNAPSHOT"] {
                let image = try await web.takeSnapshot(configuration:nil)
                let jpg = image.tiffRepresentation.flatMap { NSBitmapImageRep(data:$0) }?.representation(using:.jpeg, properties:[.compressionFactor:0.94])
                try jpg?.write(to:URL(fileURLWithPath:path+".web.jpg"))
                if let bitmap = host.bitmapImageRepForCachingDisplay(in:host.bounds) {
                    host.cacheDisplay(in:host.bounds,to:bitmap)
                    try bitmap.representation(using:.jpeg,properties:[.compressionFactor:0.94])?.write(to:URL(fileURLWithPath:path))
                }
            }
            model.contentSession.pinned = false
            model.mediaSelection = []
            model.refreshContent()
            try await Task.sleep(for: .milliseconds(200))
            model.setCaptionText(block, to: "第一次到上海。")
            try await Task.sleep(for: .milliseconds(400))
            let correctedMD = try await web.evaluateJavaScript("contentEditor.markdown()") as? String
            try check(correctedMD?.contains("上海") == true, "live Markdown reflects edited caption")
            model.undo()
            try await Task.sleep(for: .milliseconds(400))
            let originalMD = try await web.evaluateJavaScript("contentEditor.markdown()") as? String
            try check(originalMD?.contains("纽约") == true, "live Markdown follows undo")
            let result = try await web.evaluateJavaScript("""
                (() => {
                    const text='这是第一个问题，我们从这里开始。'
                    const words=Array.from({length:1693},(_,p)=>Array.from(text).map((t,i)=>({
                        text:t, space:false, start:2.8*p+i/8, end:2.8*p+(i+1)/8,
                        paragraph:p, marks:[], uses:i<6?[p*2.8+i/8]:[]
                    }))).flat()
                    const start=performance.now()
                    contentEditor.render({words,ticket:'stress',timeline:false,selection:null,scroll:0})
                    contentEditor.time(words.length-1,true)
                    const count=document.querySelectorAll('p').length
                    return [count,document.querySelector('.playing')?.textContent,Math.round(performance.now()-start)]
                })()
                """) as? [Any]
            try check(result?[0] as? Int == 1693 && result?[1] as? String == "。", "1693 paragraphs in WKWebView")
            log("CONTENT stress ms \(result?[2] ?? 0)")
        }

        let library = Workspace.shared.active
        library.load(p, url: nil)
        library.nameLibrary("采访资源库")
        let original = library.book.current.slot
        library.renameTimeline(original, to: " 长版 ")
        library.mediaSelection = [a.id]
        library.saveEvent("采访")
        let event = library.selectedEvent?.id
        library.saveCaptionStylePreset(named: "高亮")
        library.setCaptionStyle { $0.highlight = false; $0.size = 72; $0.outline = false; $0.textColor = .black }
        library.saveCaptionStylePreset(named: "黑字")
        let images = (library.project.captionStylePresets ?? []).compactMap { CaptionRenderer.preview($0.style)?.tiffRepresentation }
        try check(images.count == 2 && images[0] != images[1], "preset previews reflect different styles")
        library.addTimeline()
        let second = library.book.current.slot
        library.renameTimeline(second, to: "短版")
        try check(library.eventAssets.map(\.id) == [a.id] && library.project.clips.isEmpty &&
                  library.project.captionStylePresets?.count == 2, "new timeline inherits event and pool only")
        library.removeAssets([a.id])
        try check(library.project.assets.count == 1 && library.importError != nil, "other timeline protects shared asset")
        library.importError = nil
        library.mutate { $0.clips = [Clip(trackID: $0.videoTracks[0].id, kind: .video, assetID: a.id, start: 1, duration: 1)] }
        library.switchTimeline(original)
        try check(library.timelineTitle == "长版" && library.project.clips == p.clips, "restore first cut")
        library.closeTimeline(second)
        let home = HomeView(workspace: .shared)
        try check(home.projectCount == 1 && library.fileURL == nil, "home includes unsaved library once across timelines")
        if let path = ProcessInfo.processInfo.environment["EDITROOM_TEST_SNAPSHOT"] {
            let page = NSHostingView(rootView: home.frame(width: 880, height: 430))
            let browser = NSWindow(contentRect: NSRect(x:0, y:0, width:880, height:430),
                                   styleMask:.borderless, backing:.buffered, defer:false)
            browser.contentView = page
            TestRuntime.mount(browser)
            try await Task.sleep(for: .milliseconds(300))
            if let bitmap = page.bitmapImageRepForCachingDisplay(in: page.bounds) {
                page.cacheDisplay(in: page.bounds, to: bitmap)
                try bitmap.representation(using: .jpeg, properties: [.compressionFactor:0.94])?.write(to: URL(fileURLWithPath:path+".home.jpg"))
            }
            browser.orderOut(nil)
        }
        library.saveForTest(to: room)
        let file = try JSONDecoder().decode(SavedDocument.self, from: Data(contentsOf: room))
        try check(file.library?.timelines.count == 2 && file.library?.timelines.last?.edit?.assets.isEmpty == true, "one pool per file")
        let restored = EditorModel(slot: UUID().uuidString, background: true)
        restored.open(url: room)
        restored.switchTimeline(second)
        try check(restored.title == "采访资源库" && restored.timelineTitle == "短版" &&
                  restored.project.clips.count == 1 && !restored.book.current.closed, "reopen closed timeline after saving")
        guard let event else { throw MCPToolError("missing event") }
        restored.filterEvent(.event(event))
        try check(restored.eventAssets.count == 1, "persist event membership")
        restored.removeEvent(event)
        restored.filterEvent(.unassigned)
        try check(restored.eventAssets.count == 1 && restored.project.clips.count == 1, "remove event retains footage")
        library.switchTimeline(second)
        library.undo()
        try check(library.project.clips.isEmpty && library.project.assets.count == 1, "timeline-specific undo")
        library.switchTimeline(original)
        try check(library.project.clips.count == 2, "sibling edit survives undo")

        library.mutate { _ = script.setBreak(.paragraph,word:1,offset:0,in:&$0) }
        library.switchTimeline(second)
        try check(library.project.timelineBreaks == nil, "a sibling timeline has its own paragraphs")
        library.mutate { _ = doc.setBreak(.line,word:2,offset:1,in:&$0) }
        let librarySource = library.project.sourceBreaks
        library.switchTimeline(original)
        try check(librarySource != nil && library.project.sourceBreaks == librarySource && library.project.timelineBreaks != nil,
                  "returning to a timeline restores its layout with the shared source breaks")
        library.undo()
        try check(library.project.timelineBreaks == nil && library.project.sourceBreaks == librarySource,
                  "local undo preserves source breaks made on a sibling timeline")
        library.redo()
        try check(library.project.timelineBreaks != nil && library.project.sourceBreaks == librarySource,
                  "local redo preserves source breaks made on a sibling timeline")
        let legacy = try JSONDecoder().decode(SavedDocument.self, from: JSONEncoder().encode(SavedDocument(project:p)))
        try check(legacy.library == nil && legacy.project == p, "legacy single-timeline document")

        let recovery = EditorModel(slot: UUID().uuidString, background: true)
        let backup = recovery.recoveryURL
        defer { try? FileManager.default.removeItem(at: backup) }
        let oldBytes = try JSONEncoder().encode(legacy)
        try oldBytes.write(to: backup)
        recovery.restoreRecovery(legacy, url: nil)
        recovery.autosaveNow()
        try check(try Data(contentsOf: backup) == oldBytes, "opening a legacy recovery leaves original bytes unchanged")
        recovery.addTimeline()
        recovery.saveEvent("录音")
        recovery.autosaveNow()
        let newDoc = try JSONDecoder().decode(SavedDocument.self, from: Data(contentsOf: backup))
        try check(newDoc.library?.timelines.first?.edit?.clips == p.clips &&
                  newDoc.library?.events.first?.name == "录音", "recovery persists inactive timeline and events")
        recovery.mutate { $0.width = 1440 }
        let activeID = recovery.book.current.slot
        recovery.switchTimeline(newDoc.library?.timelines.first?.slot ?? "")
        recovery.saveCaptionStylePreset(named: "同项目样式")
        recovery.switchTimeline(activeID)
        recovery.undo()
        try check(recovery.project.width == p.width && recovery.project.captionStylePresets?.first?.name == "同项目样式",
                  "other timeline's presets survive undo")

        try FileManager.default.removeItem(at: backup)
        if TestRuntime.background {
            window.contentView = nil
            model.mutate { $0 = p }
            let pictures = ProcessInfo.processInfo.environment["EDITROOM_TEST_CARD"].map { URL(fileURLWithPath:$0) }
            try await checkCardDrag(model, pictures:pictures, temporary:dir)
        }
        if CommandLine.arguments.contains("--content-window") {
            log("CONTENT opening native drag window")
            // Keep a window visible throughout the hand-off. SwiftUI can terminate
            // the app between the two windows when the main scene was not restored.
            window.contentView = NSView(frame: host.bounds)
            try await Task.sleep(for: .milliseconds(180))
            model.inspectorSection = .content
            let timeline = CommandLine.arguments.contains("--timeline-selection")
            model.contentSession.pinned = false
            model.mediaSelection = timeline ? [] : [a.id]
            model.refreshContent()
            model.contentSession.choose(timeline ? 0..<2 : 2..<4)
            model.view.pps = 100
            let root = VStack(spacing:0) {
                HStack(spacing:0) {
                    VStack {
                        EditorToolbarRow(workspace: Workspace.shared).frame(height: 42)
                        HStack(spacing: 0) {
                            LibraryView(model: library, media: library.media).frame(width: 248)
                            InspectorView(model: library)
                        }
                    }.background(Theme.panel)
                    InspectorView(model:model).frame(width:400)
                }
                TimelinePanel(model:model).frame(height:260)
            }.preferredColorScheme(.dark).frame(width:1080,height:820)
            let probe = NSWindow(contentRect:NSRect(x:0,y:0,width:1080,height:820),styleMask:[.titled,.closable],backing:.buffered,defer:false)
            probe.isReleasedWhenClosed = false
            probe.title = "Tan Cut：探咔 · 选段拖放验收"
            probe.contentView = NSHostingView(rootView:root)
            probe.center()
            probe.makeKeyAndOrderFront(nil)
            window.orderOut(nil)
            log("CONTENT native drag window visible")
            try await Task.sleep(for: .milliseconds(800))
            let ready = try await model.contentSession.webView?.evaluateJavaScript("contentEditor.markdown()") as? String
            try check(ready?.contains("纽约") == true, "native window text ready")
            let countBefore = model.project.clips.count
            for _ in 0..<900 {
                try await Task.sleep(for:.milliseconds(200))
                if model.project.clips.count > countBefore || !probe.isVisible { break }
            }
            try check(model.project.clips.count == 4 && model.project.clips.last?.sourceStart == (timeline ? 0.4 : 4) &&
                      (model.project.clips.last?.start ?? 0) > 3.1, "native drag landed at pointer rather than append")
            model.undo()
            try check(model.project.clips.count == 2, "native drop undo")
            probe.orderOut(nil)
        }
    }
}
