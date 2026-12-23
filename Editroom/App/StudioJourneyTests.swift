import AppKit

extension SelfTest {
    /// Opt-in real CLI. Prompts and speech here are synthetic. Private interviews
    /// in --samples46 cannot be attached to these tasks or the isolated CLI.
    static func studioJourney(_ url:URL,dir:URL) async throws {
        let raw = Transcript(words:[
            .init(start:0.30,end:1.36,text:"这次只谈成本。"),
            .init(start:4,end:5.31,text:"只有成本下降，"),
            .init(start:5.33,end:6.93,text:"才能增长3.5%。"),
            .init(start:10,end:11.01,text:"开头要保留。"),
            .init(start:14,end:15.3,text:"只有成本下降，"),
            .init(start:15.32,end:17.10,text:"才可能增长3.5%。")
        ],language:"zh")
        var report = [String](), failed = [String]()
        @MainActor func record(_ name:String,_ session:InterviewSession) {
            let entry = "\(name) \(session.proof?.milliseconds ?? 0)ms \(session.lastTools.joined(separator:",")) candidates=\(session.items.map(\.id)) segments=\(session.draft?.plan.segments.map(\.candidateID) ?? [])"
            report.append(entry)
            log("46B CLI "+entry)
        }
        @MainActor func scenario(_ name:String,_ body:@MainActor () async throws -> Void) async throws {
            if let i = CommandLine.arguments.firstIndex(of:"--scenario"), CommandLine.arguments.indices.contains(i+1), CommandLine.arguments[i+1] != name { return }
            do {
                try await body()
                report.append("PASS "+name)
            } catch {
                failed.append(name)
                let description = String(describing:error).prefix(220)
                report.append("FAIL \(name) \(description)")
                log("46B scenario failed \(name) \(description)")
            }
            try report.joined(separator:"\n").write(to:dir.appendingPathComponent("journey.log"),atomically:true,encoding:.utf8)
        }
        try await scenario("cut") {
            let m = try await interviewFixture(url,transcript:raw)
            defer { m.stopInterviewPreview(); m.forgetSlot() }
            let s = m.interview, before = m.project, owner = m.book.current.slot
            @MainActor func heard() async throws {
                let limit = Date().addingTimeInterval((s.draft?.duration ?? 0)+14)
                while m.interviewMonitor != nil && Date() < limit { try await Task.sleep(for:.milliseconds(60)) }
                try verifyStudio(s.canApply && m.interviewMonitor == nil && m.project == before && m.book.timelines.count == 1,
                                 "heard complete draft, no source edit")
            }
            try await s.submit("找他说增长 3.5% 的第二处，先别剪。",on:m)
            record("find",s)
            try verifyStudio(s.draft == nil && m.project == before && s.items.count == 1 &&
                s.items.first?.id == "c4" && s.selectionOnly,"only second exact mention returned")
            try await s.submit("压到 45 秒，保留条件，做双语，原片不动。共两段，用「这次只谈成本」开头，接第一次谈增长的完整原话。",on:m)
            record("bilingual",s)
            guard let d = s.draft else { throw MCPToolError("No bilingual cut") }
            try verifyStudio(d.plan.segments.map(\.candidateID) == ["c1","c2"] && d.translatedLanguage == "en" &&
                d.plan.project.captionTracks.count == 2 && d.plan.segments[1].text.contains("只有成本下降") &&
                !s.canApply,"conditional bilingual draft requires complete audition")
            try await heard()
            try await s.submit("开头别动，第二句用另一处。就这版。",on:m)
            record("revise",s)
            guard let next = s.draft else { throw MCPToolError("No revised draft") }
            try verifyStudio(next.id == d.id && next.version > d.version && next.plan.segments.map(\.candidateID) == ["c1","c4"] &&
                next.plan.segments.first?.difference == "unchanged" && next.plan.project.captionTracks.count == 2 &&
                next.plan.segments[1].text.contains("才可能") && !s.canApply && m.project == before,
                "revision changes second line and cannot self-confirm")
            try await heard()
            // This specific segment carries the requested condition. Refusing
            // its removal and accepting a removable segment are separate gates.
            let forbidden = try? next.removing(segmentID:next.plan.segments[1].id)
            try verifyStudio(forbidden == nil && s.canApply,"cannot discard the required precondition")
            try await s.submit("就这版",on:m)
            record("confirmed",s)
            guard let receipt = s.lastReceipt, receipt.slot != owner,
                  let source = m.book.timelines.first(where:{$0.slot == owner})?.edit else { throw MCPToolError("Missing saved source") }
            let saved = try JSONDecoder().decode(SavedDocument.self,from:Data(contentsOf:m.recoveryURL))
            let newRows = CaptionLayout.blocks(m.project,track:m.project.captionTracks.last?.id){_ in nil}
            try verifyStudio(m.project.clips == next.plan.clips && source.clips == before.clips &&
                m.book.timelines.count == 2 && saved.project == m.project && newRows.contains(where:{$0.text.contains("3.5%")}),
                "one new timeline, translated text and source survive native readback")
            // Open a named copy as a user would. A recovery snapshot alone does
            // not prove the second timeline, translation and undo survive opening.
            let practice = dir.appendingPathComponent("Bilingual.room")
            try PreparedCutFile.save(saved,to:practice,named:true)
            let opened = EditorModel(slot:UUID().uuidString,background:true)
            defer { opened.forgetSlot() }
            opened.open(url:practice)
            let reloaded = CaptionLayout.blocks(opened.project,track:opened.project.captionTracks.last?.id){_ in nil}
            try verifyStudio(opened.project.clips == next.plan.clips && opened.project.captionTracks.count == 2 &&
                opened.book.timelines.count == 2 && opened.undoableCut == receipt.id && reloaded == newRows &&
                opened.project.assets.allSatisfy { FileManager.default.fileExists(atPath:$0.url.path) },
                "named bilingual project opens with media, both timelines and matching captions")
            let replay:Void? = try? await m.interview.submit("就这版",on:m)
            try verifyStudio(replay == nil && m.book.timelines.count == 2,"no repeat write from duplicate approval")
        }
        try await scenario("rephrase") {
            let m = try await interviewFixture(url,transcript:raw)
            defer { m.forgetSlot() }
            let s = m.interview
            try await s.submit("中文不动，译成英文放下面，小一号。",on:m)
            record("to-en",s)
            guard let t = m.currentCaptionTrack, t.role == .translation,let first = m.captionBlocks.first,
                  t.style.size < (m.project.captions?.style.size ?? 0) else { throw MCPToolError("No smaller translation") }
            m.setCaptionText(first,to:"We’re talking about costs today.")
            let before = m.captionBlocks, clips = m.project.clips
            try await s.submit("只把第三段英文改得更口语，第一段我改过了。",on:m)
            record("rephrase",s)
            let after = m.captionBlocks
            let other = { (b:CaptionBlock) in b.start < 9.9 || b.start >= 12 }
            log("46B scoped verify siblings=\(before.filter(other) == after.filter(other)) changed=\(before != after) source=\(m.project.clips.map(\.captionSheet) == clips.map(\.captionSheet)) action=\(s.lastAction?.rawValue ?? "none")")
            try verifyStudio(before.filter(other) == after.filter(other) && before != after &&
                m.project.clips.map(\.captionSheet) == clips.map(\.captionSheet) && s.lastAction == .revise,
                "only paragraph three changed, manual English and all source text preserved")
            try await s.submit("撤回刚才那次",on:m)
            try verifyStudio(m.captionBlocks == before,"undo revision preserves manual translation")
        }
        try await scenario("reverse") {
            let e = Transcript(words:[.init(start:0.3,end:3.8,text:"We use C++ and it grew by 3.5%."),
                                    .init(start:4.2,end:6.6,text:"We cannot remove the condition.")],language:"en")
            let m = try await interviewFixture(url,transcript:e)
            defer { m.forgetSlot() }
            let s = m.interview, main = m.project.captions
            try await s.submit("把英文翻成中文，保留 3.5% 和 C++。",on:m)
            record("to-zh",s)
            let target = m.captionBlocks.map(\.text).joined()
            try verifyStudio(m.project.captions == main && target.contains("3.5%") && target.contains("C++") &&
                CaptionLanguage.chinese(target) && target == CaptionLanguage.screen(target),"English to Chinese keeps values and style")
        }
        try await scenario("reference") {
            let m = try await interviewFixture(url,transcript:raw)
            defer { m.forgetSlot() }
            let s = m.interview, before = m.project
            for _ in 0..<160 {
                if m.media.soundURL(m.project.assets[0].id) != nil { break }
                try await Task.sleep(for:.milliseconds(40))
            }
            var ref = CaptionReference("这次只谈成本。只有成本下降，才能增长3.5%。开头要保留。只有成本下降，才可能增长3.5%。另一个不存在的分支和漏读的句子。")
            ref.service = .device
            s.attach(ref,on:m)
            try await s.submit("照这份稿识别，里面会说 SkillHub 和 Claude Code。",on:m)
            record("recognize",s)
            let transcript = m.captionBlocks.map(\.text).joined()
            try verifyStudio(m.project.previousCaptions != nil && s.lastAction == .recognize && s.lastReceipt != nil &&
                !transcript.isEmpty && !transcript.contains("分支") && !transcript.contains("SkillHub") &&
                s.attachment == nil,"scoped on-device recognition ignores unsaid references")
            try await s.submit("撤回刚才那次",on:m)
            try verifyStudio(m.project == before,"recover previous captions after assisted recognition")
        }
        try await scenario("stop") {
            let m = try await interviewFixture(url,transcript:raw)
            defer { m.forgetSlot() }
            let s = m.interview, before = m.project
            let request = "把片头音量降低 3 dB。"
            s.send(request,on:m)
            for _ in 0..<50 where !s.busy { try await Task.sleep(for:.milliseconds(20)) }
            try verifyStudio(s.busy,"real CLI task started")
            try await Task.sleep(for:.milliseconds(300))
            s.send("停一下",on:m)
            try await Task.sleep(for:.milliseconds(500))
            try verifyStudio(!s.busy && s.input == request && m.project == before && s.lastReceipt == nil,"stop prevents late write and keeps request")
        }
        try verifyStudio(failed.isEmpty && !report.isEmpty, failed.isEmpty ? "requested journey scenarios" : "journey failed scenarios \(failed)")
    }
}
