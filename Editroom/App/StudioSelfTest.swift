import AppKit
import SwiftUI
import AVFoundation

extension SelfTest {
    static func verifyStudio(_ pass:Bool,_ message:String) throws {
        if !pass { throw MCPToolError(message) }
        log("46B pass \(message)")
    }

    /// Compare asset-time marks with an independent decoder. ffprobe applies
    /// the edit list before reporting displayed frames, including empty edits.
    private static func checkSourceIndices(_ folder:URL) async throws {
        struct Probe:Decodable {
            struct Frame:Decodable { let best_effort_timestamp_time:String }
            let frames:[Frame]
        }
        for name in ["ordinary","reordered","variable","cut","delay"] {
            let file = folder.appendingPathComponent(name)
            let bytes = try Data(contentsOf:file.appendingPathExtension("json"))
            let expected = try JSONDecoder().decode(Probe.self,from:bytes).frames
                .compactMap { Double($0.best_effort_timestamp_time) }
            let asset = AVURLAsset(url:file.appendingPathExtension("mp4"))
            guard let track = try await asset.loadTracks(withMediaType:.video).first,
                  let grid = try await SourceGrid.read(track,duration:asset.load(.duration).seconds,
                                                      rate:Double(track.load(.nominalFrameRate))) else {
                throw MCPToolError("Missing source grid: \(name)")
            }
            let same = zip(grid.points,expected).allSatisfy { abs($0-$1) < 0.000001 }
            try verifyStudio(expected.count > 100 && expected.count == grid.count && same &&
                             grid.index(grid.time(grid.count-1)) == grid.count-1 &&
                             grid.time(grid.count) > grid.time(grid.count-1),
                             "ffprobe \(name) \(grid.count)/\(expected.count) asset-time samples")
        }
    }

    static func testingWindow() -> NSWindow {
        // Retain a disposable window for the interactive probes. In background
        // mode it is never ordered, and there is no last-window delegate.
        let anchor = NSWindow(contentRect:NSRect(x:-4096,y:-4096,width:4,height:4),
                              styleMask:[.titled],backing:.buffered,defer:false)
        anchor.isReleasedWhenClosed = false
        anchor.ignoresMouseEvents = true
        anchor.alphaValue = 0
        anchor.isExcludedFromWindowsMenu = true
        TestRuntime.mount(anchor)
        return anchor
    }

    /// Use a disposable 60s, 30fps movie with audio. Never edit an open project.
    static func checkStudio(_ movie:URL, _ dir:URL) async throws {
        let anchor = testingWindow()
        defer { anchor.orderOut(nil) }
        let files = FileManager.default
        try files.createDirectory(at:dir,withIntermediateDirectories:true)
        if let i = CommandLine.arguments.firstIndex(of:"--caption-compare"), i+1 < CommandLine.arguments.count {
            try await compareCaptionBreaks(movie,folder:URL(fileURLWithPath:CommandLine.arguments[i+1]),dir:dir)
            return
        }
        if CommandLine.arguments.contains("--settings66") {
            try await checkSettings(dir)
            return
        }
        if let i = CommandLine.arguments.firstIndex(of:"--source-document"), i+1 < CommandLine.arguments.count {
            guard TestRuntime.background else { throw MCPToolError("Background only") }
            let words = URL(fileURLWithPath:CommandLine.arguments[i+1])
            try await verifySourceDocument(movie,words:words,dir:dir)
            return
        }
        let work = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at:work,withIntermediateDirectories:true)
        defer { try? files.removeItem(at:work) }
        let url = work.appendingPathComponent("采访样片.mp4")
        try files.copyItem(at:movie,to:url)
        if CommandLine.arguments.contains("--local-check64") {
            try await checkLocalSpeech(url)
            return
        }
        if CommandLine.arguments.contains("--transcript64") {
            try checkHourTranscript()
            try checkTimelineTranscript()
            try checkCaptionFlow()
            try checkRecognitionScopes()
            try await checkRecognitionAudio(url)
            try await checkTranscriptReuse(dir:dir)
            try await checkReviewAccess()
            log("TRANSCRIPT 64 PASS")
            return
        }
        if CommandLine.arguments.contains("--picker62") {
            try await checkAgentPicker(url,dir:dir)
            return
        }
        if CommandLine.arguments.contains("--models62") {
            try await checkAgentModels()
            return
        }
        if CommandLine.arguments.contains("--reuse62") {
            try await checkReusableMedia(url,dir:dir)
            return
        }
        if CommandLine.arguments.contains("--views61") {
            try await checkInlineWorkspace(url,dir:dir)
            return
        }
        let model = EditorModel(slot:UUID().uuidString,background:true)
        guard let a = await model.media.importFile(url), a.hasAudio, a.duration >= 59.99 else { throw MCPToolError("fixture") }
        var p = Project()
        p.assets = [a]; p.fps = 30; p.inPoint = 1; p.outPoint = 4
        model.mutate { $0 = p }
        let initial = model.cutStamp
        let scale = model.view.pps
        model.mediaSelection = [a.id]
        model.focusArea(.media)
        for _ in 0..<80 {
            if !model.browser.range.grid.points.isEmpty { break }
            try await Task.sleep(for:.milliseconds(25))
        }
        try verifyStudio(model.browser.range.grid.count == 1800 && !model.browser.range.grid.points.isEmpty,"index 1800 presentation samples")
        let grid = model.browser.range.grid
        try verifyStudio((0..<1800).allSatisfy { abs(grid.time($0)*30-Double($0)) < 0.00001 } &&
                         abs(grid.time(1800)-60)<0.00001,"asset clock from first through last sample including H.264 preroll")
        if let i = CommandLine.arguments.firstIndex(of:"--source-cases46"),CommandLine.arguments.indices.contains(i+1) {
            try await checkSourceIndices(URL(fileURLWithPath:CommandLine.arguments[i+1]))
        }
        model.browser.range.cursor = 240
        model.performSource(.setIn)
        model.browser.range.cursor = 419
        model.performSource(.setOut)
        model.performSource(.zoomIn)
        try verifyStudio(model.browser.range.zoom == 2 && model.view.pps == scale && model.project == p && model.cutStamp == initial,"source zoom / I/O does not edit project or timeline viewport")
        let token = model.beginSourceDrag([a.id]) as String
        model.browser.range.cursor = 540
        model.performSource(.setOut)
        guard let payload = model.frozenSource(token).first else { throw MCPToolError("missing frozen drag") }
        let drag = model.makeClips(payload,at:0,videoTrack:p.videoTracks[0].id,audioTrack:p.audioTracks[0].id)
        func correct(_ clips:[Clip]) -> Bool {
            clips.count == 2 && clips.allSatisfy { $0.sourceStart == 8 && $0.duration == 6 } &&
                clips[0].linkID != nil && clips[0].linkID == clips[1].linkID && clips[0].start == clips[1].start
        }
        try verifyStudio(correct(drag) && model.payloadDuration(payload) == 6,"drag freezes [240,420), 180 frames linked AV")
        model.browser.range.cursor = 419
        model.performSource(.setOut)
        model.addSource(a.id)
        try verifyStudio(correct(model.project.clips),"double-click / plus [8s,14s)")
        model.mediaSelection = [a.id]
        model.focusArea(.media)
        model.addSource(a.id,append:true)
        try verifyStudio(model.project.clips.count == 4 && correct(model.project.clips.filter { $0.start >= 6 }) && model.frozenSource(token).isEmpty,"append and reject stale drag")
        try verifyStudio(model.project.inPoint == 1 && model.project.outPoint == 4 && model.view.pps == scale,"timeline I/O and zoom preserved")
        for fps in [30000.0 / 1001,60000.0 / 1001,48000] {
            var r = SourceRange(grid:SourceGrid(duration:60,rate:fps))
            r.cursor = 240; r.mark(true); r.mark(false)
            try verifyStudio(abs((r.upper-r.lower)*fps-1)<0.00001,"one sample at \(fps)")
            r.cursor = 59; r.mark(false)
            try verifyStudio(r.start == nil && r.end == 60,"crossed out clears conflicting in")
            r.cursor = r.grid.count-1; r.mark(true)
            try verifyStudio(r.end == nil && r.upper == 60,"last sample uses tail")
        }
        var vfr = SourceRange(grid:SourceGrid(duration:1,rate:30,timestamps:[0,0.02,0.05,0.19,0.7]))
        vfr.cursor = 2; vfr.mark(true); vfr.mark(false)
        try verifyStudio(vfr.lower == 0.05 && vfr.upper == 0.19 && vfr.grid.index(0.18) == 2,"VFR actual sample interval")
        let before = model.project
        model.mediaSelection = [a.id]
        model.saveEvent("访谈",includeSelection:false)
        try verifyStudio(model.selectedEvent?.members.isEmpty == true,"empty event does not capture selection")
        guard let e = model.selectedEvent?.id else { throw MCPToolError("event missing") }
        model.assignEvent([a.id],to:e)
        model.saveEvent("花絮",includeSelection:false)
        guard let b = model.selectedEvent?.id else { throw MCPToolError("event missing") }
        model.reorderEvent(b,before:e)
        model.assignEvent([a.id],to:b)
        try verifyStudio(model.book.events.map(\.id) == [b,e] && model.book.events.last?.members.isEmpty == true && model.eventAssets == [a],"single owner and explicit ordering")
        model.removeEvent(b)
        try verifyStudio(model.eventFilter == .all && model.project == before,"delete event retains project and files")
        model.undo()
        try verifyStudio(model.book.events.first?.members == [a.id] && model.project == before,"undo restores event order and members")
        let slot = model.book.current.slot
        model.filterEvent(.event(b))
        model.addTimeline()
        model.filterEvent(.unassigned)
        model.assignEvent([a.id],to:e)
        model.switchTimeline(slot)
        try verifyStudio(model.eventFilter == .event(b) && model.eventAssets.isEmpty && model.project == before,"per-tab filter and shared membership")
        model.undo()
        try verifyStudio(model.eventAssets == [a] && model.project == before,"cross-tab event undo leaves clips unchanged")
        try verifyStudio(files.fileExists(atPath:url.path),"source remains present")
        try await verifyStudioAssistant(movie,dir:dir)
        try await verifySpeech(a,dir:dir)
        let args = CommandLine.arguments
        if args.contains("--audition46") { try await verifyAudition(movie) }
        if args.contains("--pointer46") { try await verifyPreviewPointer(url,dir:dir) }
        if args.contains("--workbench46") { try await verifyWindow(url,dir:dir) }
        if let i = args.firstIndex(of:"--samples46"),args.indices.contains(i+1) {
            try await studioCases(URL(fileURLWithPath:args[i+1]),to:dir)
        }
        if let i = args.firstIndex(of:"--corpus46"),args.indices.contains(i+1) {
            try await studioCorpus(URL(fileURLWithPath:args[i+1]),to:dir)
        }
        TestRuntime.verify()
        log("46B STUDIO PASS")
    }

    /// A 111-frame extract doubled in speed becomes 56 frames. Frame rounding
    /// crosses into a word from the next answer. It must not appear for 1/60 s.
    static func verifyRetimedCaptions(_ original: Project) throws {
        var p = original
        p.fps = 30
        let source = CaptionTrack()
        var copy = CaptionTrack()
        copy.purpose = .independent
        p.captions = source
        p.captionAlternates = [copy]
        for i in p.clips.indices {
            p.clips[i].sourceStart = 0.3
            p.clips[i].duration = 3.7
        }
        guard let i = p.clips.firstIndex(where: { $0.kind == .audio }) else { throw MCPToolError("missing audio") }
        let opening = SpeechCue(words:[.init(start:0.3,end:1.36,text:"开头。")],suppressPunctuation:true)
        let neighbour = SpeechCue(words:[.init(start:4,end:5.31,text:"另一段。")],suppressPunctuation:true)
        p.clips[i].captioned = true
        p.clips[i].captionSheet = [opening,neighbour]
        p.clips[i].captionDubs = [copy.id:[opening,neighbour]]
        let all = Set(p.clips.map(\.id))
        p.setSpeed(ids:all,speed:2)
        let read: (Project, UUID, Bool) -> [CaptionBlock] = { edit,track,prose in
            CaptionLayout.blocks(edit,track:track,manuscript:prose){_ in nil}
        }
        try verifyStudio(abs(p.duration-56.0/30)<1e-6 && p.captionTracks.allSatisfy {
            read(p,$0.id,false).map(\.text) == ["开头"] && read(p,$0.id,true).map(\.text) == ["开头。"]
        },"retiming excludes adjacent half-frame text on every track and in the manuscript")
        let atSpeed = read(p,source.id,false)
        try verifyStudio(abs((atSpeed.first?.end ?? 0)-0.61)<1e-6,"display hold follows the same source clock as speech")
        var trimmed = original
        trimmed.fps = 30
        trimmed.captions = source
        trimmed.clips[i].captioned = true
        trimmed.clips[i].sourceStart = 3
        trimmed.clips[i].duration = 2
        let boundary = SpeechCue(words:[.init(start:2,end:3.01,text:"漏入"),.init(start:3.3,end:3.31,text:"啊"),
                                        .init(start:4.99,end:5.5,text:"越界")])
        trimmed.clips[i].captionSheet = [boundary]
        let short = read(trimmed,source.id,false)
        try verifyStudio(short.map(\.text) == ["啊"] && abs((short.first?.start ?? 0)-0.3)<1e-6 &&
                         abs((short.first?.end ?? 0)-1.23)<1e-6,
                         "clip trims discard boundary slivers without discarding a real short word")
        trimmed.clips[i].captionSheet = [SpeechCue(words:[.init(start:4.96,end:6,text:"保留")])]
        try verifyStudio(read(trimmed,source.id,false).map(\.text) == ["保留"],"intentional full-frame partial cue stays visible")
    }

    static func verifySpeech(_ a:MediaAsset,dir:URL) async throws {
        var p = Project()
        p.assets = [a]
        let link = UUID()
        p.clips = [
            Clip(trackID:p.videoTracks[0].id,kind:.video,assetID:a.id,start:0,duration:60,linkID:link),
            Clip(trackID:p.audioTracks[0].id,kind:.audio,assetID:a.id,start:0,duration:60,linkID:link)]
        try verifyRetimedCaptions(p)
        let m = EditorModel(slot:UUID().uuidString,background:true)
        m.mutate { $0 = p }
        try await verifyRecognition(p,dir:dir)
        try await verifyLocalSpelling(p,dir:dir)
        var dialogue = p
        let turn:[Transcript.Word] = [.init(start:0.1,end:1,text:"今天只谈成本",speaker:"s1"),
                                     .init(start:1,end:1.7,text:"还有收入",speaker:"s2")]
        let baseline = dialogue.captionRevision{_ in nil}
        dialogue = try EditorModel.stageMix(turn,targets:p.mixTargets,retry:true,reference:CaptionReference(),base:p,prior:baseline).0
        let words = ContentDocument(dialogue,assetID:nil){_ in nil}.words
        try verifyStudio(words.count == 2 && words.first?.paragraph != words.last?.paragraph,
                         "explicit speaker change with no pause starts a manuscript paragraph")
        let sample = "“Claude Code”，我们做到了3.5%！花了1,000元，−2.5℃，12:30，C++、v2.1、F-16。"
        try verifyStudio(CaptionLanguage.screen(sample) == "Claude Code我们做到了3.5%花了1,000元−2.5℃12:30C++v2.1F-16","decorative punctuation only")
        let ref = CaptionReference("SkillHub，Claude Code，TanCool")
        let voice:[Transcript.Word] = [
            .init(start:0.3,end:1,text:"我们今天"),
            .init(start:1.02,end:1.87,text:"聊剪辑。"),
            .init(start:2.98,end:4.2,text:"下一句请保留。"),
            .init(start:6,end:6.23,text:"把"),
            .init(start:6.24,end:6.75,text:"claude"),
            .init(start:6.76,end:7.05,text:"code"),
            .init(start:7.07,end:7.47,text:"接进"),
            .init(start:7.50,end:7.84,text:"skillhub"),
            .init(start:7.87,end:8.2,text:"之后，"),
            .init(start:8.57,end:9.48,text:"效率提高了"),
            .init(start:9.52,end:10.27,text:"3.5%。")]
        try m.commitCaptionMix(voice,targets:p.mixTargets,retry:true,reference:ref)
        let bilingual:[Transcript.Word] = [
            .init(start:0.2,end:0.8,text:"先看中文版。",speaker:"A"),
            .init(start:1.3,end:1.8,text:"Yes,",speaker:"B"),
            .init(start:1.83,end:2.2,text:"C++",speaker:"B"),
            .init(start:2.22,end:2.8,text:"works.",speaker:"B"),
            .init(start:4,end:5.9,text:"成本降低3.5%。",speaker:"A")]
        let batches = SpeechSegmentation.make(bilingual,reference:CaptionReference(),style:CaptionStyle(),size:CGSize(width:1920,height:1080))
        try verifyStudio(batches.map(\.shown).joined(separator:" ") == "先看中文版 Yes, C++ works. 成本降低3.5%" &&
                         batches.first?.canonical == "先看中文版。","language changes preserve English punctuation and Chinese manuscript")
        let initial = m.captionBlocks
        log("46B tokens \(initial.map(\.text))")
        try verifyStudio(initial.count >= 3 && initial[0].text == "我们今天聊剪辑" && initial[1].text == "下一句请保留","first-pass reading cues")
        try verifyStudio(initial.contains(where:{$0.text.contains("Claude Code")}) && initial.contains(where:{$0.text.contains("SkillHub")}) &&
                         initial.contains(where:{$0.text.contains("3.5%")}),"reference spelling, intact proper names and number")
        let script = CaptionReference("我们今天聊剪辑。下一句请保留。把 Claude Code 接进 SkillHub 之后，效率提高了35%。这是没有说的新句子。")
        let c = script.prepare(voice).map(\.text).joined()
        try verifyStudio(script.isScript && c.contains("3.5%") && !c.contains("35%") && !c.contains("新句子"),"reference never inserts skipped words or changes quantity")
        let first = initial[0], second = initial[1]
        let target = m.splitCaption(first,value:first.text,caret:4)
        let split = m.captionBlocks
        try verifyStudio(split.count == initial.count+1 && split[0].id == first.id && split[0].text == "我们今天" &&
            split[1].id == target && split[1].text == "聊剪辑" && split[2] == second &&
            split[0].start == first.start && split[1].end == first.end, "Return preserves neighbouring row, identity and interval")
        m.undo()
        try verifyStudio(m.captionBlocks == initial,"one undo restores original cues")
        m.setCaptionText(first,to:"我们今天做剪辑")
        let doc = m.contentDocument(nil)
        try verifyStudio(doc.text(doc.whole).contains("我们今天做剪辑。") && m.captionBlocks[0].text == "我们今天做剪辑","caption correction retains manuscript punctuation")
        let base = m.project
        let original = m.captionBlocks
        m.duplicateCaptionTrack()
        guard let id = m.currentCaptionTrack?.id, let main = m.project.captions?.id, let copy = m.captionBlocks.first else { throw MCPToolError("missing second track") }
        m.setCaptionStyle { $0.size = 42 }
        m.setCaptionText(copy,to:"Independent line")
        m.toggleTrackVisibility(main)
        let after = m.contentDocument(nil)
        try verifyStudio(m.project.captionTracks.count == 2 && m.project.captions?.style == base.captions?.style &&
            m.currentCaptionTrack?.style.size == 42 && m.blocks(on:main) == original && after.text(after.whole) == doc.text(doc.whole),"two styles, visibility and text isolation")
        m.toggleCaptionLock(id)
        let frozen = m.project
        m.setCaptionText(m.captionBlocks[0],to:"blocked")
        m.setCaptionStyle { $0.size = 80 }
        try verifyStudio(m.project == frozen && m.captionReadOnly,"locked text and style")
        m.toggleCaptionLock(id)
        m.toggleTrackVisibility(main)
        let url = dir.appendingPathComponent("test-sheet.room")
        m.saveForTest(to:url)
        let saved = try JSONDecoder().decode(SavedDocument.self,from:Data(contentsOf:url))
        var expected = m.project
        expected.stampRelativePaths(projectDir:dir)
        try verifyStudio(saved.project == expected,"sheet data and stable IDs round trip")
        let layout = TimelineLayout(project:saved.project,rowHeight:42)
        let rendered = CaptionStack.layers(saved.project,transcript:{_ in nil})
        let boxes = CaptionStack.compose(rendered.filter{$0.start<=1 && $0.end>1},output:CGSize(width:1920,height:1080))
        try verifyStudio(layout.captionRows.count == 2 && boxes.count == 2 && boxes[0].box.maxY < boxes[1].box.minY,
                         "two C rows and separated automatic output geometry")
        try verifyStudio(boxes.allSatisfy{ $0.image.extent.contains(CGPoint(x:$0.glyph.midX,y:1080-$0.glyph.midY)) },
                         "preview geometry matches renderer bounds")
        let rowIDs = m.allCaptionBlocks.map(\.id)
        try verifyStudio(Set(rowIDs).count == rowIDs.count,"unique row IDs across lanes")
        let before = m.captionBlocks
        m.selectCaptionTrack(main)
        try m.commitCaptionMix(voice,targets:p.mixTargets,retry:true,reference:ref)
        if m.captionBlocks.first?.text != "我们今天做剪辑" || m.blocks(on:id) != before {
            log("46B retry primary \(m.captionBlocks.map(\.text)), dub same \(m.blocks(on:id)==before)")
        }
        try verifyStudio(m.captionBlocks.first?.text == "我们今天做剪辑" && m.blocks(on:id) == before,"re-recognition preserves hand edit and other lanes")
        m.undo()
        let inner = m.splitCaption(m.captionBlocks[1],value:"下一句请保留",caret:3)
        try verifyStudio(inner != nil && m.captionBlocks.contains(where:{$0.id == inner && $0.estimated}),"split in one ASR token marks display estimate")
        m.undo()
        try await verifyTranslation(m,dir:dir)
        if CommandLine.arguments.contains("--ui46") { try await inspectWorkspace(m,asset:a,dir:dir) }
        m.selectCaptionTrack(main)
        var duplicate = m.project.clips[1]
        duplicate.id = UUID(); duplicate.start = 60
        m.mutate { $0.clips.append(duplicate) }
        let again = m.captionBlocks.filter { $0.clipID == duplicate.id }
        guard let b = again.first else { throw MCPToolError("missing repeated cue") }
        m.setCaptionText(b,to:"只改第二处")
        try verifyStudio(m.captionBlocks.first?.text == "我们今天做剪辑" && m.captionBlocks.contains(where:{$0.text == "只改第二处"}),"same file two occurrences edited independently")
    }
}
