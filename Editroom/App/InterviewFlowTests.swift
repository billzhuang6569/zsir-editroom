import AppKit
import SwiftUI

extension SelfTest {
    static func checkFlow(_ args: [String], _ movie: URL) async throws {
        func option(_ flag: String) -> URL? {
            guard let i = args.firstIndex(of:flag), i+1 < args.count else { return nil }
            return URL(fileURLWithPath:args[i+1])
        }
        let asr = try option("--transcript").map { try JSONDecoder().decode(Transcript.self,from:Data(contentsOf:$0)) }
        let real = asr != nil
        let count = args.contains("--ten") ? 10 : 1
        let label = real ? "E6" : "E1"
        let questions = try option("--prompts").map { try String(contentsOf:$0,encoding:.utf8).split(separator:"\n").map(String.init) } ?? [
            "只查不改。按原顺序列出两处谈降价的完整原话。",
            "用「这次只谈成本」开头，接第一次谈降价的完整原话。共两段，剪成 45 秒内，保留前提和数字。",
            "开头不动，只换第二段。换成带「才可以」的另一次降价原话，保留前提和数字。"
        ]
        var success = 0
        for n in 1...count {
            let m = try await interviewFixture(movie,transcript:asr)
            defer { m.forgetSlot() }
            if real {
                m.nameLibrary("采访实测")
                m.renameTimeline(m.book.current.slot,to:"访谈原版")
            }
            var window: NSWindow?
            if args.contains("--flow-window") || args.contains("--interactive") {
                m.resume()
                m.agentPanelOpen = true
                let w = NSWindow(contentRect:NSRect(x:0,y:0,width:1290,height:850),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
                w.isReleasedWhenClosed = false
                w.title = "Tan Cut：探咔 · 46A 采访剪辑实测"
                w.appearance = NSAppearance(named:.darkAqua)
                let workspace = Workspace(testing:m)
                let layout = VStack(spacing:0) {
                    EditorToolbarRow(workspace:workspace).frame(height:42).background(Theme.panel)
                    ContentView(model:m)
                }
                w.contentView = NSHostingView(rootView:layout.preferredColorScheme(.dark))
                if TestRuntime.background { TestRuntime.mount(w) }
                else {
                    w.center()
                    w.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps:true)
                }
                window = w
                try await Task.sleep(for:.milliseconds(650))
            }
            func capture(_ name: String) async throws {
                guard let root = option("--capture-dir"), let view = window?.contentView else { return }
                try await Task.sleep(for:.milliseconds(275))
                view.layoutSubtreeIfNeeded()
                if let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds) {
                    view.cacheDisplay(in:view.bounds,to:bitmap)
                    if let data = bitmap.representation(using:.jpeg,properties:[.compressionFactor:0.88]) {
                        try data.write(to:root.appendingPathComponent(name+".jpg"),options:.withoutOverwriting)
                    }
                }
            }
            var recording: Task<Void,Never>?
            if let root = option("--record-dir"), let view = window?.contentView {
                recording = Task { @MainActor in
                    let start = ProcessInfo.processInfo.systemUptime
                    var times: [Double] = []
                    defer {
                        try? JSONEncoder().encode(times).write(to:root.appendingPathComponent("times.json"),options:.atomic)
                    }
                    var k = 0
                    while !Task.isCancelled, k < 1500 {
                        if let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds) {
                            view.cacheDisplay(in:view.bounds,to:bitmap)
                            if let data = bitmap.representation(using:.jpeg,properties:[.compressionFactor:0.72]) {
                                do {
                                    try data.write(to:root.appendingPathComponent(String(format:"ui-%05d.jpg",times.count)),options:.withoutOverwriting)
                                    times.append(ProcessInfo.processInfo.systemUptime - start)
                                } catch { return }
                            }
                        }
                        k += 1
                        do { try await Task.sleep(for:.milliseconds(450)) } catch { return }
                    }
                }
            }
            defer { recording?.cancel(); window?.orderOut(nil) }
            try await capture("00-ready")
            let s = m.interview, original = m.project, slot = m.book.current.slot, cursor = m.playhead
            if real {
                for _ in 0..<120 where m.media.waveforms.isEmpty { try await Task.sleep(for:.milliseconds(50)) }
            }
            let e = try m.interviewEvidence(scope:.timeline)
            if let old = option("--legacy-round") {
                let saved = try JSONDecoder().decode(SavedDocument.self,from:Data(contentsOf:old))
                guard let pending = saved.edits?.rounds.values.first, var source = saved.library?.timelines.first(where: { $0.slot == pending.parent })?.edit else {
                    throw MCPToolError("缺少历史记录")
                }
                source.usePool(of:saved.project)
                let test = EditorModel(slot:UUID().uuidString,background:true)
                defer { test.forgetSlot() }
                test.load(saved.project,url:nil,library:saved.library,edits:saved.edits)
                _ = try await test.reverseCut(round:pending.id,redo:false,request:.local("undo_round",pending.id))
                guard test.project != source && source.assets.allSatisfy({ $0.bookmark == nil }) else { throw MCPToolError("历史差异未复现") }
                for i in source.assets.indices { source.assets[i].bookmark = test.project.assets[i].bookmark }
                guard test.project == source else { throw MCPToolError("另有其他差异") }
                log("46A PASS legacy reopen difference isolated to missing bookmark only")
            }
            if let index = args.firstIndex(of:"--rehearse"), index+1 < args.count {
                let blocks = try e.whole(args[index+1].split(separator:",").map(String.init))
                let d = try CutDraft.make(CutRecipe(blocks:blocks,maximumMs:45000),in:e)
                log("46A projection \(d.plan.segments.map(\.intervals)) edges=\(e.acousticEdges.count)")
                if let url = option("--export-movie") {
                    await BaseVideo.load()
                    guard !FileManager.default.fileExists(atPath:url.path), await export(d.plan.project,m.media,ExportSettings(),to:url) else {
                        throw MCPToolError("试听导出失败")
                    }
                }
                return
            }
            func require(_ b: Bool, _ msg: String) throws { if !b { throw MCPToolError(msg) } }
            if args.contains("--list-candidates") {
                for c in e.candidates {
                    let recipe = CutRecipe(blocks:try e.whole([c.id]),maximumMs:45000)
                    let ok = (try? CutDraft.make(recipe,in:e)) != nil
                    log("\(c.id) \(c.start)-\(c.end) \(ok ? "OK" : "BLOCK") \(c.text)")
                }
                return
            }
            if let room = option("--sample") {
                // The exercise file is an independent project. It must not share
                // operation identity with the worked example if both are opened.
                let doc = SavedDocument(project:m.project,library:m.book,edits:CutLedger())
                try JSONEncoder().encode(doc).write(to:room,options:.withoutOverwriting)
            }
            func waitForPlayback(_ until: Double) async throws {
                let deadline = Date().addingTimeInterval(until+14)
                while m.interviewMonitor != nil && Date() < deadline {
                    try await Task.sleep(for:.milliseconds(70))
                }
                try require(m.interviewMonitor == nil && s.problem == nil && m.playhead == cursor,
                            "播放未正常结束 \(s.problem ?? "")")
                if let d = s.draft {
                    try require(d.isPreviewed && (s.canApply || !d.plan.canApply),"试听未覆盖全片 \(d.heard.count)/\(d.plan.segments.count)")
                }
            }
            if args.contains("--capture-only") { return }
            if args.contains("--campaign") {
                for (i,q) in questions.enumerated() {
                    let before = s.draft?.key
                    do {
                        try await s.submit(q,on:m)
                        let ids = s.draft?.plan.segments.map(\.candidateID) ?? []
                        let frames = s.draft?.plan.total ?? 0
                        let didChange = before != s.draft?.key
                        log("PRODUCT \(i+1) \(s.lastTools.isEmpty ? 0 : s.proof?.milliseconds ?? 0)ms tools=\(s.lastTools) items=\(s.items.map(\.id).prefix(8)) draft=\(ids) frames=\(frames) changed=\(didChange) warnings=\(s.errors) review=\(s.draft?.plan.warnings ?? [])")
                        try await capture("step-\(i+1)")
                        if didChange, let d = s.draft {
                            try await waitForPlayback(d.duration)
                            if let target = option("--draft-dir") {
                                let url = target.appendingPathComponent("v\(i+1).mp4")
                                await BaseVideo.load()
                                guard !FileManager.default.fileExists(atPath:url.path), await export(d.plan.project,m.media,ExportSettings(),to:url) else { throw MCPToolError("导出失败") }
                            }
                        }
                    } catch {
                        log("PRODUCT \(i+1) blocked \(InterviewSession.message(error)) tools=\(s.lastTools) failures=\(s.errors.prefix(3))")
                    }
                    try require(original == m.project && m.book.timelines.count == 1,"source changed")
                }
                return
            }
            if args.contains("--interactive") {
                if let i = args.firstIndex(of:"--picks"), i+1 < args.count {
                    for id in args[i+1].split(separator:",") {
                        let row = try e.candidate(String(id))
                        try s.collect(ContentSelection(e.doc,row.words),on:m)
                    }
                }
                let stop = Date().addingTimeInterval(900)
                while window?.isVisible == true && Date() < stop {
                    try await Task.sleep(for:.milliseconds(250))
                }
                m.stopInterviewPreview(); m.interview.cancel()
                return
            }
            if args.contains("--monitor") {
                let d = try CutDraft.make(CutRecipe(blocks:e.whole(["c1","c2"]),maximumMs:45000),in:e)
                try m.auditionCut(d.plan.project,range:0..<d.duration,label:"test",id:nil)
                let t = Date()
                try await waitForPlayback(d.duration)
                try require(Date().timeIntervalSince(t) >= d.duration-0.2,"播放过早结束")
                log("46A PASS native monitor \(d.duration)")
                return
            }
            var stage = 0
            func ask(_ prompt: String) async throws {
                stage += 1
                try await s.submit(prompt,on:m)
                try await capture("0\(stage)-response")
                let ids = s.draft?.plan.segments.map(\.candidateID) ?? []
                log("\(label).\(n).\(stage) \(s.proof?.milliseconds ?? 0)ms first=\(Int((s.firstResult ?? 0)*1000)) tools=\(s.lastTools.joined(separator:",")) items=\(s.items.map(\.id).prefix(10)) draft=\(ids) failures=\(s.errors.count)")
                try require(m.project == original && m.book.timelines.count == 1, "source changed")
                if let idx = args.firstIndex(of:"--expect-flow"), idx+1 < args.count {
                    let steps = args[idx+1].components(separatedBy:"|")
                    let found = stage == 1 ? s.items.map(\.id) : ids
                    try require(steps.count == 3 && found.joined(separator:",") == steps[stage-1],"原话或顺序不符")
                }
            }
            do {
                try require(questions.count >= 3,"需要三轮任务")
                try await ask(questions[0])
                try require(s.draft == nil && !s.items.isEmpty && (real || s.items.map(\.id) == ["c2","c4"]), "原话定位错误")
                try await ask(questions[1])
                guard let a = s.draft else { throw MCPToolError("没有草稿") }
                try require(a.plan.canApply && a.plan.segments.count == 2 &&
                           (real || a.plan.segments.map(\.candidateID) == ["c1","c2"]), "初稿选段不符")
                try await waitForPlayback(a.duration)
                try await ask(questions[2])
                guard let b = s.draft else { throw MCPToolError("没有追改") }
                try require(b.id == a.id && b.version > a.version && b.plan.segments.count == 2 &&
                            b.plan.segments[0].difference == "unchanged" && b.plan.segments[1].difference == "replaced" &&
                            (real || b.plan.segments.map(\.candidateID) == ["c1","c4"]), "追改不符")
                try await waitForPlayback(b.duration)
                try await capture("04-ready-to-apply")
                try await s.submit("就这版",on:m)
                try await capture("05-applied")
                if let recording {
                    try await Task.sleep(for:.milliseconds(900))
                    recording.cancel()
                    await recording.value
                }
                guard let r = s.lastReceipt, let old = m.book.timelines.first(where: { $0.slot == slot })?.edit else {
                    throw MCPToolError("未收到写入回执")
                }
                try require(r.slot != slot && r.run != nil && m.book.timelines.count == 2 && m.project.clips == b.plan.clips &&
                            old.clips == original.clips, "source changed")
                if let url = option("--export-movie") {
                    await BaseVideo.load()
                    guard !FileManager.default.fileExists(atPath:url.path), await export(m.project,m.media,ExportSettings(),to:url) else {
                        throw MCPToolError("短版导出失败")
                    }
                }
                let copy = try Data(contentsOf:m.recoveryURL)
                if let url = option("--review-room") { try copy.write(to:url,options:.withoutOverwriting) }
                let saved = try JSONDecoder().decode(SavedDocument.self,from:copy)
                if real {
                    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    try FileManager.default.createDirectory(at:tmp,withIntermediateDirectories:true)
                    defer { try? FileManager.default.removeItem(at:tmp) }
                    let link = tmp.appendingPathComponent("review.room")
                    try copy.write(to:link,options:.withoutOverwriting)
                    let named = EditorModel(slot:UUID().uuidString,background:true)
                    defer { named.forgetSlot() }
                    named.open(url:link)
                    try require(named.project.clips == b.plan.clips && named.undoableCut == r.id, "具名工程打开失败")
                    try await named.interview.submit("撤销本轮",on:named)
                    try require(named.book.timelines.count == 1 && named.project == original,"具名工程撤回失败")
                    try await named.interview.submit("重做本轮",on:named)
                    try require(named.book.timelines.count == 2 && named.project.clips == b.plan.clips,"具名工程重做失败")
                    log("46A PASS E6 named project open → undo → redo")
                }
                let reopened = EditorModel(slot:UUID().uuidString,background:true)
                defer { reopened.forgetSlot() }
                reopened.load(saved.project,url:nil,library:saved.library,edits:saved.edits)
                try require(reopened.project.clips == b.plan.clips && reopened.undoableCut == r.id,"重开回读失败")
                try await reopened.interview.submit("撤销本轮",on:reopened)
                if reopened.project != original {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = .sortedKeys
                    let a = try JSONSerialization.jsonObject(with:encoder.encode(original)) as! [String:Any]
                    let b = try JSONSerialization.jsonObject(with:encoder.encode(reopened.project)) as! [String:Any]
                    let diff = Set(a.keys).union(b.keys).filter { key in
                        (try? CutHash.json([a[key] ?? NSNull()])) != (try? CutHash.json([b[key] ?? NSNull()]))
                    }
                    log("DIFF keys=\(diff.sorted()) bookmarks=\(original.assets.first?.bookmark != nil)→\(reopened.project.assets.first?.bookmark != nil)")
                }
                try require(reopened.project == original && reopened.book.current.slot == slot && reopened.book.timelines.count == 1, "source changed")
                log("46A PASS \(label) \(n) frames=\(a.plan.total)→\(b.plan.total) clips=\(r.count) sourceEqual=true new=1 undoAfterReopen=true")
                success += 1
            } catch {
                m.stopInterviewPreview()
                let message = InterviewSession.message(error)
                log("46A FAIL \(label) \(n) stage=\(stage) tools=\(s.lastTools) errors=\(s.errors.prefix(4)) \(message)")
                if message == "source changed" || count == 1 { throw error }
            }
        }
        log("\(label) first-pass \(success)/\(count)")
        guard success*10 >= count*8 else { throw MCPToolError("通过率不足") }
    }
}
