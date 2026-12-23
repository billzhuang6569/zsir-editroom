import Foundation

extension SelfTest {
    static func verifyStudioStorage(_ next:Project,dir:URL) throws {
        let root = dir.appendingPathComponent(UUID().uuidString,isDirectory:true)
        let files = FileManager.default
        try files.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? files.removeItem(at:root) }
        var old = SavedDocument(version:1,project:Project(),library:LibraryBook(),edits:CutLedger())
        let data = try JSONEncoder().encode(old)
        let current = SavedDocument(project:next,library:old.library,edits:old.edits)
        for named in [false,true] {
            let url = root.appendingPathComponent(named ? "Named.room":"Recovery.room")
            try data.write(to:url)
            let backup = url.appendingPathExtension("v46a-backup")
            if named { try Data("older".utf8).write(to:backup) }
            try PreparedCutFile.save(current,to:url,named:named)
            let exact = try Data(contentsOf:named ? url.appendingPathExtension("v46a-backup-2") : backup)
            let restored = try JSONDecoder().decode(SavedDocument.self,from:Data(contentsOf:url))
            try verifyStudio(exact == data && restored.version == 2 && restored.project.captionTracks == next.captionTracks &&
                restored.library == current.library && restored.edits == current.edits,
                "46A → 46B \(named ? "named" : "recovery") preserves exact bytes, lanes and ledger")
            let staged = try PreparedCutFile.stage(current,url:url,named:named)
            try Data("changed".utf8).write(to:staged.temporary)
            let before = try Data(contentsOf:url)
            let rejected:Void? = try? staged.replace()
            let after = try Data(contentsOf:url)
            try verifyStudio(rejected == nil && after == before,"tampered stage cannot replace saved document")
        }
        old.version = 99
        let other = root.appendingPathComponent("Future.room")
        let future = try JSONEncoder().encode(old)
        try future.write(to:other)
        let rejected:Void? = try? PreparedCutFile.save(current,to:other)
        let remaining = try Data(contentsOf:other)
        try verifyStudio(rejected == nil && remaining == future,"future version untouched")
    }

    static func verifyStudioBridge(_ next:Project,dir:URL) async throws {
        let m = EditorModel(slot:UUID().uuidString,background:true)
        defer { m.forgetSlot() }
        m.mutate { $0 = next }
        let client = MCPServer.Client(id:"studio-client",name:"Studio test",lastSeen:Date())
        func run(_ name:String,_ args:[String:Any] = [:]) async throws -> [String:Any] {
            let output = try await MCPTools.call(name,args,model:m,client:client)
            guard let value = output.first?["text"] as? String,
                  let result = try JSONSerialization.jsonObject(with:Data(value.utf8)) as? [String:Any] else {
                throw MCPToolError("Unstructured reply from \(name)")
            }
            return result
        }
        func bind(_ args:[String:Any],id:String)->[String:Any] {
            args.merging(["operationID":id,"expectedProjectID":m.cutStamp.projectID,
                          "expectedTimelineSlot":m.book.current.slot]) { value,_ in value }
        }
        let details = try await run("get_project")
        let tracks = details["caption_tracks"] as? [[String:Any]]
        let status = try await run("caption_status")
        try verifyStudio(tracks?.count == 3 && status["translating"] as? Bool == false &&
                         details["marked_range"] == nil,"external MCP enumerates lanes, jobs, no implicit marks")
        let t = next.captionTracks[1]
        let query = try await run("get_captions",["track_id":t.id.uuidString,"query":"Independent"])
        let ambiguous = try? await run("get_captions")
        let invalid = try? await run("set_captions",bind(["hidden":true],id:"ambiguous"))
        let row = m.blocks(on:t.id)[0]
        try verifyStudio(query["matches"] as? Int == 1 && ambiguous == nil && invalid == nil && next == m.project,
                         "multiple tracks require a target, rejected edits leave project intact")
        let edit = bind(["track_id":t.id.uuidString,"edit":[["cue_id":row.id,"text":"Precisely here."]]],id:"row")
        _ = try await run("set_captions",edit)
        let saved = m.project
        let replay = try await run("set_captions",edit)
        log("46B bridge replay=\(String(describing:replay["replayed"])) lane=\(m.blocks(on:t.id).first?.text ?? "nil") unchanged=\(m.project == saved)")
        try verifyStudio(replay["replayed"] as? Bool == true && m.project == saved &&
                         m.blocks(on:t.id).first?.text == "Precisely here." &&
                         m.project.clips[1].captionSheet == next.clips[1].captionSheet,
                         "exact cue targeted once, original unchanged")
        m.toggleCaptionLock(t.id)
        let locked = m.project
        var attempt = edit
        attempt["operationID"] = "locked"
        let blocked = try? await run("set_captions",attempt)
        try verifyStudio(blocked == nil && m.project == locked,"external MCP obeys track locks")
        let a = next.assets[0]
        m.media.expect(next.assets)
        _ = await m.media.restore(next.assets)
        m.mediaSelection = [a.id]
        m.focusArea(.media)
        for _ in 0..<80 {
            if !m.browser.range.grid.points.isEmpty { break }
            try await Task.sleep(for:.milliseconds(25))
        }
        let mark = ["use_marked_range":true]
        let missing = try? await run("get_content_selection",mark)
        m.browser.range.cursor = 240; m.performSource(.setIn)
        m.browser.range.cursor = 419; m.performSource(.setOut)
        let project = try await run("get_project",mark)
        let range = project["marked_range"] as? [String:Any]
        let plan = try await run("plan_content_edit",mark)
        try verifyStudio(missing == nil && range?["duration"] as? Double == 6 &&
                         range?["source_end_exclusive"] as? Double == 14,"explicit I/O selection uses source clock")
        guard let id = plan["plan_id"] as? String else { throw MCPToolError("Missing range plan") }
        m.browser.range.cursor = 450; m.performSource(.setOut)
        let stale = try? await run("apply_content_edit",bind(["confirm":true,"plan_id":id],id:"stale"))
        try verifyStudio(stale == nil && m.project == locked,"changing source marks invalidates pending plan")
        m.browser.range.cursor = 419; m.performSource(.setOut)
        let add = bind(["use_marked_range":true,"asset_id":a.id.uuidString],id:"source")
        _ = try await run("add_clip",add)
        let added = m.project.clips.filter { c in !locked.clips.contains(where:{$0.id == c.id}) }
        try verifyStudio(added.count == 2 && added.allSatisfy{$0.sourceStart == 8 && $0.duration == 6} &&
                         added[0].linkID != nil && added[0].linkID == added[1].linkID,
                         "MCP marked range creates linked 180-frame AV")
    }
}
