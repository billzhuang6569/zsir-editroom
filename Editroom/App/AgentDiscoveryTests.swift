import Foundation

extension SelfTest {
    /// Opt-in only. Pass a disposable copy and its authorized transcript. Only
    /// the built-in CLI receives text, never the video, path or user's project.
    static func checkDiscoveryConversation(_ movie: URL, transcriptURL: URL) async throws {
        guard TestRuntime.background, TestRuntime.silent else { throw MCPToolError("Silent background only") }
        let transcript = try JSONDecoder().decode(Transcript.self,from: Data(contentsOf: transcriptURL))
        let m = try await interviewFixture(movie, transcript: transcript)
        let s = m.interview, asset = m.project.assets[0]
        defer { s.dialog.close(); m.stopInterviewPreview(); m.forgetSlot() }
        let sheet = SourceCaptions.make(transcript.words, partial:false, preserving:nil)
        m.mutate {
            $0.sourceCaptions = [asset.id:sheet]
            $0.clips = []
            $0.captions = nil
        }
        let doc = m.contentDocument(asset.id)
        let full = try m.interviewEvidence(scope:.asset(asset.id))
        guard let sentence = full.candidates.first(where: { $0.text.contains("模型可以选择") }) else {
            throw MCPToolError("Missing model-selection passage in interview fixture")
        }
        let narrow = ContentSelection(doc,sentence.words)
        let ref = AgentReference(asset)
        s.bind(ref)
        m.mediaSelection = [asset.id]
        var identity:CodexDialog.Identity?
        let prompts = [
            "找出他直接夸豆包工作很省时间的话，剪出来",
            "那就找3句你觉得是金句的",
            "你查找的范围是timeline还是素材本身？",
            ref.token+" 这里面有没有值得剪出来的3句话",
            "帮我剪出一个30s左右的精华版，方便我发抖音"
        ]
        for (index,prompt) in prompts.enumerated() {
            if index == 1 {
                m.inspectorSection = .content
                m.contentSession.load(doc,select:narrow)
                let scope = try InterviewScope.current(m)
                let evidence = try m.interviewEvidence(scope:scope)
                try verifyStudio(scope == .words(narrow) && evidence.candidates.count == 1,"one incidental sentence only")
            }
            if index == 4 {
                guard let list = s.board else { throw AgentBoard.stale }
                try await s.place(list.order,on:m,at:0)
                try verifyStudio(m.project.duration > 0,"manual add before clearing test timeline")
                m.mutate { $0.clips = []; $0.captions = nil }
                m.selection = []
                m.mediaSelection = []
                m.contentSession.reset()
                m.jumpContent(to:0)
                s.clearReferences()
                let scope = try s.scope(on:m)
                try verifyStudio(scope == .timeline && m.project.duration == 0 && s.references.isEmpty,
                                 "empty timeline, no selection or mention")
            }
            let base = m.project, stamp = m.cutStamp, previous = s.messageID
            s.sendMessage(prompt,on:m)
            var calls = 0
            for tick in 0..<8600 {
                if calls != s.lastTools.count || tick % 400 == 0 {
                    calls = s.lastTools.count
                    log("DISCOVERY progress turn=\(index+1) calls=\(calls) last=\(s.lastTools.last ?? "-")")
                }
                try await Task.sleep(for:.milliseconds(50))
                if !s.busy && (s.messageID != previous || s.problem != nil) { break }
            }
            TestRuntime.verify()
            log("DISCOVERY turn=\(index+1) tools=\(s.lastTools) rows=\(s.board?.count ?? 0) seconds=\(s.draft?.duration ?? 0) errors=\(s.errors.count)")
            for record in s.currentMessage.searches {
                log("DISCOVERY scope=\(record.scope) read=\(record.readCount)/\(record.candidateCount)")
            }
            for row in s.currentMessage.delivery?.rows ?? [] {
                log("DISCOVERY interval=\(row.item.selection.start)..<\(row.item.selection.end)")
            }
            if let error = s.problem { throw MCPToolError(error) }
            if identity == nil { identity = s.dialog.identity }
            try verifyStudio(s.dialog.identity == identity && identity != nil && s.dialog.launches == 1 &&
                             s.dialog.completed == index+1 && base == m.project && stamp == m.cutStamp && !s.busy,
                             "turn \(index+1) same Codex thread without writing")
            switch index {
            case 0:
                try verifyStudio(s.lastTools.contains("search_segments") && !s.reply.isEmpty && s.board == nil,
                                 "no invented time-saving endorsement")
            case 1,3:
                try verifyStudio(s.boardMessageID == s.messageID && s.board?.count == 3 && s.board?.source == asset.id &&
                                 s.board?.rows.contains(where: { $0.candidate.start < narrow.start || $0.candidate.end > narrow.end }) == true,
                                 "three source quotes outside incidental selection")
            case 2:
                try verifyStudio(s.reply.contains("素材") || s.reply.localizedCaseInsensitiveContains(asset.name),
                                 "explains actual source")
            default:
                guard let draft = s.draft else { throw MCPToolError("No draft from empty timeline") }
                try m.validateCut(draft)
                try verifyStudio(draft.evidence.scope.sourceID == asset.id && (25...35).contains(draft.duration) &&
                                 draft.plan.project.clips.contains { $0.kind == .video && $0.assetID == asset.id } &&
                                 draft.plan.project.clips.contains { $0.kind == .audio && $0.assetID == asset.id } &&
                                 m.interviewMonitor != nil,"roughly 30s playable source draft, untouched empty timeline")
            }
        }
    }
}
