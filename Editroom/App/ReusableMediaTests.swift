import AppKit
import SwiftUI

extension SelfTest {
    /// The movie was copied to a temporary directory by checkStudio. Optional
    /// replay only reads a fixture, never opens or saves its project, never
    /// contacts an agent and never logs transcript text.
    static func checkReusableMedia(_ url:URL,dir:URL) async throws {
        guard TestRuntime.background,TestRuntime.silent else { throw MCPToolError("Requires silent self-test") }
        let fs = FileManager.default
        let file = Transcripts.folder.appendingPathComponent(ReverseAudio.cacheName(for:url)+".json")
        guard !fs.fileExists(atPath:file.path) else { throw MCPToolError("Use a disposable movie") }
        let replay:SavedDocument?, transcript:Transcript
        let args = CommandLine.arguments
        if let i = args.firstIndex(of:"--source-room62"),args.indices.contains(i+2) {
            let doc = try JSONDecoder().decode(SavedDocument.self,from:Data(contentsOf:URL(fileURLWithPath:args[i+1])))
            guard doc.project.assets.count == 1,doc.project.folders?.isEmpty != false else { throw MCPToolError("Single-source fixture required") }
            replay = doc
            transcript = try JSONDecoder().decode(Transcript.self,from:Data(contentsOf:URL(fileURLWithPath:args[i+2])))
        } else { replay = nil; transcript = sourceExample }
        Transcripts.shared.install(transcript,for:url)
        defer { Transcripts.shared.forget(url);try? fs.removeItem(at:file) }
        let m = EditorModel(slot:UUID().uuidString,background:true)
        defer { m.leaveSource(); m.forgetSlot() }
        guard let a = await m.media.importFile(url,replacing:replay?.project.assets.first),a.hasAudio else { throw MCPToolError("audio required") }
        var p = replay?.project ?? Project()
        p.assets = [a]
        if let replay {
            let heard = p.mixTargets
            let seen = Set(CaptionLayout.blocks(p){ _ in nil }.map(\.clipID))
            try verifyStudio(!heard.isEmpty && heard.isSubset(of:seen),"replay: \(heard.count) original voices project without the cache")
            m.setContentShelf(replay.library?.contentShelf ?? [])
        }
        p.clips = [];p.captions = nil
        m.mutate { $0 = p }
        let doc = m.contentDocument(a.id)
        try verifyStudio(doc.words.count == transcript.words.count && doc.words.count >= 4,"source manuscript: \(doc.words.count) words")
        if replay != nil {
            let saved = m.contentShelf
            let live = saved.filter { (try? m.contentParts([$0])) != nil }
            log("REPLAY shelf \(live.count)/\(saved.count)")
        }
        let s = m.contentShelf.first?.selection ?? ContentSelection(doc,0..<4)
        try await studioSnapshot(TimelinePanel(model:m),width:1230,height:352,url:dir.appendingPathComponent("empty.jpg")) { view in
            guard let canvas = m.timelineCanvas else { throw MCPToolError("missing canvas") }
            m.setView(scrollY:0)
            for kind in ["content","io","cart"] {
                let at = m.project.duration
                let old = m.project.clips.count
                if kind == "io" {
                    m.mediaSelection = [a.id]
                    m.focusArea(.media)
                    for _ in 0..<150 where m.browser.range.grid.points.isEmpty {
                        try await Task.sleep(for:.milliseconds(25))
                    }
                    let grid = m.browser.range.grid
                    m.browser.range.cursor = grid.index(s.start)
                    try verifyStudio(m.performSource(.setIn),"I sets source start")
                    m.browser.range.cursor = max(grid.index(s.start),grid.index(s.end-0.00001))
                    try verifyStudio(m.performSource(.setOut),"O sets inclusive source end")
                    let range = m.browser.range
                    let v = Clip(trackID:p.videoTracks[0].id,kind:.video,assetID:a.id,start:at,duration:1)
                    guard let box = canvas.magicWindowRect(of:v,in:p) else { throw AgentBoard.stale }
                    let token = m.beginSourceDrag([a.id]) as String
                    let info = MarkedDropInfo(token,window:canvas.window,point:CGPoint(x:canvas.magicWindowX(at),y:box.midY))
                    defer { info.draggingPasteboard.releaseGlobally() }
                    try verifyStudio(canvas.draggingEntered(info) == .copy && canvas.draggingUpdated(info) == .copy &&
                                     canvas.ghosts.count == 2 && canvas.ghosts.allSatisfy {
                                         $0.assetID == a.id && abs($0.sourceStart-range.lower) < 0.00001 &&
                                         abs($0.duration - (range.upper-range.lower)) <= 1/p.fps
                                     },"private source pasteboard previews exactly the I/O range")
                    let ghosts = canvas.ghosts
                    try verifyStudio(canvas.performDragOperation(info) && m.project.clips.suffix(2).map(\.sourceStart) == ghosts.map(\.sourceStart)
                                     && m.browser.frozen == nil,"native I/O drop commits and clears the drag token")
                } else if kind == "cart" {
                    if m.contentShelf.isEmpty { m.setContentShelf([m.contentItem(s),m.contentItem(ContentSelection(doc,4..<6))]) }
                    try verifyStudio(m.insertContent(m.contentShelf,at:at),"whole cart inserts")
                } else {
                    try verifyStudio(m.insertContent(s,at:at),"content selection inserts")
                }
                let added = Set(m.project.clips.dropFirst(old).filter { $0.kind == .audio }.map(\.id))
                let rows = m.captionBlocks.filter { added.contains($0.clipID) }
                try verifyStudio(!added.isEmpty && Set(rows.map(\.clipID)) == added && rows.allSatisfy {
                    guard let clip = m.project.clip($0.clipID) else { return false }
                    return clip.usesSourceCaptions == true && $0.start >= clip.start-1e-7 && $0.end <= clip.end+1e-7
                },"\(kind) places \(rows.count) trimmed captions on \(added.count) linked sounds")
                m.zoomToFit()
                try await Task.sleep(for:.milliseconds(90))
                try studioFrame(view,dir.appendingPathComponent(kind+".jpg"))
                let box = rows.first.flatMap { canvas.captionRect($0) }
                log("C1 \(kind) y=\(box?.minY ?? -1) scroll=\(m.view.scrollY) ruler=\(TimelineLayout.ruler)")
                try verifyStudio(box.map { $0.minY >= TimelineLayout.ruler && $0.maxY <= canvas.bounds.height } == true,
                                 "\(kind) first caption is fully visible below the ruler")
                if kind == "io" {
                    // An earlier build can leave a complete caption lane just
                    // above the visible area, even when another clip is added.
                    m.setView(scrollY:TimelineLayout.captionSpace(m.project))
                    let extra = m.project.duration
                    let payload = m.markedPayload(id:a.id,from:s.start,until:s.end)!
                    m.insert(m.makeClips(payload,at:extra,videoTrack:p.videoTracks[0].id,audioTrack:p.audioTracks[0].id))
                    try await Task.sleep(for:.milliseconds(90))
                    try verifyStudio(m.captionBlocks.first(where:{ $0.start >= extra-1e-7 }).flatMap { canvas.captionRect($0) }.map {
                        $0.minY >= TimelineLayout.ruler
                    } == true,"new placement also reveals a caption lane hidden by the prior build")
                    m.undo()
                }
                if kind != "cart" { m.undo() }
            }
        }
        if replay == nil {
            try await checkPastMedia(url)
            // A project saved before source sheets may have only its original mix.
            Transcripts.shared.forget(url)
            try? fs.removeItem(at:file)
            try await checkLegacyTake(url)
        }
        TestRuntime.verify()
        log("REUSABLE MEDIA PASS")
    }
}

extension SelfTest {
    static func checkPastMedia(_ url:URL) async throws {
        let m = try await interviewFixture(url,transcript:sourceExample)
        let s = m.interview, initial = m.project, asset = initial.assets[0]
        defer { m.leaveSource();m.forgetSlot() }
        let text = m.contentDocument(asset.id)
        let quote = ContentSelection(text,0..<4), assetPick = m.contentItem(quote)
        let timelineDoc = m.contentDocument(nil)
        let timelinePick = m.contentItem(ContentSelection(timelineDoc,0..<4))
        m.setContentShelf([assetPick,timelinePick])
        guard let line = m.inspectorRows(asset.id).first else { throw AgentBoard.stale }
        try verifyStudio(m.updateSourceCaptions(asset.id,rows:[line]) {
            $0.setCaptionText(line,to:line.text.replacingOccurrences(of:"豆包",with:"飞书"))
        },"correct a quote after saving it")
        let saved = m.readPassages(m.contentShelf)
        try verifyStudio(saved[0].available && saved[0].quote.text.contains("飞书") &&
                         (try? m.contentParts([m.contentItem(quote)])) == nil,
                         "a saved source anchor survives spelling changes but a stale selection cannot silently commit")
        let before = m.project
        try verifyStudio(m.insertContent([assetPick],at:m.project.duration) &&
                         m.captionBlocks.contains { $0.start >= before.duration && $0.text.contains("飞书") } &&
                         m.captionBlocks.contains { $0.start < before.duration && $0.text.contains("豆包") },
                         "only new placements take the revised source text")
        m.undo()
        m.mutate { p in
            for i in p.clips.indices { p.clips[i].start += 2 }
        }
        let moved = m.readPassages(m.contentShelf)[1]
        try verifyStudio(moved.available && abs(moved.quote.start - timelinePick.selection.start - 2) < 1e-6,
                         "a moved timeline quote follows the same voice and source-word IDs")
        let old = try m.interviewEvidence(scope:.timeline)
        guard let candidate = old.candidates.first, abs(candidate.start-2.4) < 0.04 else { throw AgentBoard.stale }
        try s.present([candidate],in:old,prompt:"first")
        guard let message = s.boardMessageID,let row = s.board?.rows.first else { throw AgentBoard.stale }
        m.mutate { p in
            // Occupy exactly the same record time with an unrelated source range.
            for i in p.clips.indices {
                p.clips[i].id = UUID()
                p.clips[i].sourceStart = 4
                p.clips[i].duration = 4
            }
        }
        try verifyStudio(!m.readPassages(m.contentShelf)[1].available,"replaced occurrence is identified in the cart")
        try verifyStudio((try? s.dragParts([row.id],on:m)) == nil &&
                         (try? s.delivery(for:message)?.restored(on:m)) == nil,
                         "a new edit cannot inherit old automatic editing authority")
        let previousEnd = m.project.duration
        try await s.copyDelivery([row.id],owner:message,on:m,at:previousEnd)
        try verifyStudio(m.project.clips.suffix(2).allSatisfy { abs($0.sourceStart-0.4) < 0.04 } &&
                         m.captionBlocks.contains { $0.start >= previousEnd && $0.text.contains("豆包") },
                         "timeline answer copies original frames and captions, never a replacement at the same timecode")
        m.mutate { $0.clips = []; $0.captions = nil }
        try await s.copyDelivery([row.id],owner:message,on:m,at:0)
        let restored = m.project
        try verifyStudio(restored.captions?.id == initial.captions?.id && m.captionBlocks.first?.text.contains("豆包") == true,
                         "empty destination restores the original subtitle lane with the stored cut")
        m.mutate { $0.videoTracks[0].locked = true }
        let locked = m.project
        try verifyStudio((try? s.manualParts([row.id],owner:message,on:m)) == nil && m.project == locked,
                         "reusable cards cannot bypass locked tracks")
        m.mutate { $0 = restored }
        let other = try await interviewFixture(url,transcript:sourceExample)
        defer { other.forgetSlot() }
        let foreign = try? s.delivery(for:message)?.manualParts([row.id],on:other)
        try verifyStudio(foreign == nil,"a prior reply cannot address another project")
        m.media.forget(asset.id)
        try verifyStudio((try? s.manualParts([row.id],owner:message,on:m)) == nil && m.project == restored,
                         "missing media disables reuse without substituting a different file")
    }
}

extension SelfTest {
    static func checkLegacyTake(_ url:URL) async throws {
        let m = try await interviewFixture(url,transcript:sourceExample)
        let a = m.project.assets[0], s = m.interview
        defer { m.forgetSlot() }
        let e = try m.interviewEvidence(scope:.asset(a.id))
        try verifyStudio(e.speech?.partial == true && m.contentTranscript(a) == nil,
                         "legacy project with verified mix words and no separate recognition file")
        guard let c = e.candidates.first else { throw AgentBoard.stale }
        try s.present([c],in:e,prompt:"Find highlights")
        guard let row = s.board?.rows.first,let owner = s.boardMessageID else { throw AgentBoard.stale }
        m.mutate { p in for i in p.clips.indices { p.clips[i].duration = 10 } }
        guard let payload = m.markedPayload(id:a.id,from:0,until:10) else { throw AgentBoard.stale }
        let incoming = m.makeClips(payload,at:0,videoTrack:m.project.videoTracks[0].id,audioTrack:m.project.audioTracks[0].id)
        let newIDs = Set(incoming.map(\.id))
        m.insert(incoming)
        try verifyStudio(m.captionBlocks.contains(where:{ newIDs.contains($0.clipID) && $0.text.contains("豆包") && $0.start < 3 }),"I/O replacement keeps the only available original cue")
        m.mutate { $0.clips = []; $0.captions = nil }
        try await s.copyDelivery([row.id],owner:owner,on:m,at:0)
        try verifyStudio(m.captionBlocks.first?.text.contains("豆包") == true &&
                         !m.captionBlocks.contains(where:{ $0.text.contains("提案") }),
                         "raw card still restores the selected original speech after deleting the only mix")
    }
}

/// No global pasteboard, cursor event or drag session. Feed a private AppKit
/// pasteboard into the real destination methods, with a window-local point.
private final class MarkedDropInfo:NSObject,NSDraggingInfo {
    let draggingDestinationWindow:NSWindow?
    let draggingLocation:NSPoint
    let draggingPasteboard = NSPasteboard.withUniqueName()
    let draggingSourceOperationMask:NSDragOperation = .copy
    let draggedImageLocation:NSPoint = .zero
    let draggedImage:NSImage? = nil
    let draggingSource:Any? = nil
    let draggingSequenceNumber = 62
    var draggingFormation:NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight:NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
    func slideDraggedImage(to screenPoint:NSPoint) {}
    override func namesOfPromisedFilesDropped(atDestination dropDestination:URL) -> [String]? { nil }
    func enumerateDraggingItems(options enumOpts:NSDraggingItemEnumerationOptions = [], for view:NSView?,
                                classes classArray:[AnyClass], searchOptions:[NSPasteboard.ReadingOptionKey:Any] = [:],
                                using block:(NSDraggingItem,Int,UnsafeMutablePointer<ObjCBool>) -> Void) {}
    init(_ token:String, window:NSWindow?, point:NSPoint) {
        draggingDestinationWindow = window
        draggingLocation = point
        super.init()
        draggingPasteboard.setString(token,forType:.string)
    }
}
