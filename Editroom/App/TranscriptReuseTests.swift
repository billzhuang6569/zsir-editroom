import Foundation

extension SelfTest {
    static func checkTranscriptReuse(dir: URL) async throws {
        let fm = FileManager.default
        let folder = dir.appendingPathComponent("reuse-" + UUID().uuidString)
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:folder) }
        let first = folder.appendingPathComponent("source")
        let copy = folder.appendingPathComponent("copy")
        let renamed = folder.appendingPathComponent("renamed")
        var bytes = Data(repeating:7,count:2_200_000)
        try bytes.write(to:first)
        func key(_ url: URL, _ audio: String = "1:all", _ lang: String = "zh-CN") throws -> TranscriptSource {
            try TranscriptSource.identify(url,audio:audio,language:lang)
        }
        let id = try key(first)
        try fm.copyItem(at:first,to:copy)
        try fm.moveItem(at:copy,to:renamed)
        try verifyStudio(try key(first) == id && key(renamed) == id,"T14 same file, copy and rename")
        try verifyStudio(try key(first,"2:all") != id && key(first,"1:left") != id &&
                         key(first,"1:all","en-US") != id,"T14 track, channel and language isolation")
        bytes[1_111_111] = 8
        try bytes.write(to:first)
        try verifyStudio(try key(first) != id,"T14 same name and size with changed middle bytes")
        let cache = folder.appendingPathComponent("index")
        let store = TranscriptArchive(root:cache)
        let a = UUID(), b = UUID()
        let words = [Transcript.Word(start:0,end:0.8,text:"窦包工作")]
        let row = SpeechCue(id:"source",words:words,hidden:true,review:"local only")
        let layout = [a.uuidString + ":us0":[ContentBreak(offset:2,kind:.paragraph)]]
        var sheet = SourceCaptions(cues:[row],partial:true,original:words)
        try verifyStudio(TranscriptEdition(sheet,owner:a,breaks:layout) == nil,"T15 partial mix stays local")
        sheet.partial = false
        guard let base = TranscriptEdition(sheet,owner:a,breaks:layout) else { throw MCPToolError("Invalid T15 fixture") }
        try verifyStudio(base.sheet.cues.first?.hidden == nil && base.sheet.cues.first?.review == nil,"T15 hidden and review state stay local")
        try await store.publish(base,for:id,parent:nil,origin:"speech")
        var pinned = Project()
        let asset = MediaAsset(id:b,path:renamed.path,name:"copy",kind:.audio,duration:2,width:0,height:0,fps:0,hasAudio:true)
        pinned.assets = [asset]
        base.attach(to:&pinned,owner:b,source:id,reviewing:false)
        try verifyStudio(pinned.sourceBreaks?[b]?[b.uuidString + ":us0"]?.first?.offset == 2,
                         "T15 remap source paragraphs to new asset ID")
        let data = try JSONEncoder().encode(SavedDocument(project:pinned))
        sheet.cues[0].words[0].text = "豆包工作"
        guard let left = TranscriptEdition(sheet,owner:a,breaks:layout) else { throw MCPToolError("Invalid T15 edit") }
        let before = await store.lookup(id)
        try verifyStudio(before.preferred == base,"T15 unsaved correction is private")
        try await store.publish(left,for:id,parent:base,origin:"project")
        let auto = try await store.publish(base,for:id,parent:nil,origin:"speech",automatic:true)
        try verifyStudio(auto.preferred == left,"T15 ASR cannot overwrite correction")
        let fresh = await store.lookup(try key(renamed))
        try verifyStudio(fresh.preferred == left && TranscriptEdition(pinned,owner:b) == base,"T15 new versus pinned project")
        sheet.cues[0].words[0].text = "豆包"
        guard let right = TranscriptEdition(sheet,owner:a,breaks:layout) else { throw MCPToolError("Invalid T15 branch") }
        let session = TranscriptReuseSession(testArchive:store)
        session.reset(pinned)
        var independent = pinned
        right.attach(to:&independent,owner:b,source:id,reviewing:true)
        try fm.removeItem(at:renamed)
        try verifyStudio(!session.canRead(asset,in:independent),"T15 offline source is read-only for word extraction")
        session.saved(independent)
        await session.waitForPublication()
        let conflict = await store.lookup(id)
        try verifyStudio(conflict.preferred == base && conflict.alternatives == [left,right],"T15 sibling revisions keep common ancestor")
        try fm.removeItem(at:cache)
        let reopened = try JSONDecoder().decode(SavedDocument.self,from:data).project
        try verifyStudio(reopened == pinned && TranscriptEdition(reopened,owner:b) == base,
                         "T15 project is readable without media or local index")
        let document = folder.appendingPathComponent("saved.room")
        try data.write(to:document)
        await store.rebuild(right,for:id,owner:b,from:document)
        try verifyStudio(await store.lookup(id).preferred == nil,"T15 recovery state cannot rebuild the saved index")
        await store.rebuild(base,for:id,owner:b,from:document)
        try verifyStudio(await store.lookup(id).preferred == base,"T15 rebuild from saved project")
        try await store.publish(left,for:id,parent:base,origin:"project")
        let undo = try await store.publish(base,for:id,parent:left,origin:"project")
        try verifyStudio(undo.preferred == base && undo.alternatives.isEmpty,"T15 save after undo makes a revision")
    }
}
