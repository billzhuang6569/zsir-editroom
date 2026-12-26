import Foundation

extension SelfTest {
    private struct QuoteArchive:Decodable {
        struct Entry:Decodable { let edition:TranscriptEdition }
        let entries:[Entry]
    }

    /// Opt-in only. Sends the supplied source manuscript and request through
    /// the normal Codex turn. All edit and audition checks use a scratch slot.
    static func checkQuoteReplay(_ movie:URL,sheetURL:URL,requestURL:URL,resultURL:URL) async throws {
        guard TestRuntime.background, TestRuntime.silent else { throw MCPToolError("Silent background mode required") }
        TestRuntime.verify()
        let files = FileManager.default
        guard !files.fileExists(atPath:resultURL.path) else { throw MCPToolError("Use an unused result path") }
        let data = try Data(contentsOf:sheetURL)
        let decoder = JSONDecoder()
        let sheet:SourceCaptions
        if let direct = try? decoder.decode(SourceCaptions.self,from:data) {
            sheet = direct
        } else {
            let archive = try decoder.decode(QuoteArchive.self,from:data)
            guard let first = archive.entries.first else { throw MCPToolError("Missing source sheet") }
            sheet = first.edition.sheet
        }
        guard !sheet.words.isEmpty else { throw MCPToolError("The source sheet is empty") }
        let raw = try String(contentsOf:requestURL,encoding:.utf8)
        let original = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard original.first == "@", let split = original.firstIndex(where:\.isWhitespace), split > original.startIndex else {
            throw MCPToolError("The request must begin with @media-name")
        }
        let name = String(original[original.index(after:original.startIndex)..<split])
        guard !name.isEmpty else { throw MCPToolError("Missing @media-name") }

        let m = try await interviewFixture(movie,transcript:Transcript(words:sheet.words,language:"zh"))
        let s = m.interview
        defer { s.dialog.close(); m.stopInterviewPreview(); m.forgetSlot() }
        guard let source = m.project.assets.first else { throw MCPToolError("Missing replay media") }
        m.mutate { project in
            project.fps = 25
            project.clips = []
            project.assets[0].name = name
            project.sourceCaptions = [source.id:sheet]
        }
        let base = m.project, stamp = m.cutStamp
        let reference = AgentReference(base.assets[0])
        m.mediaSelection = [source.id]
        s.bind(reference)
        let request = reference.token + original[split...]
        let cli = try s.agent.requireCLI(), skill = try InterviewSkill.load()
        let clock = ContinuousClock()
        let warmStarted = clock.now
        s.dialog.prewarm(cli:cli,skill:skill)
        while !s.dialog.connected && clock.now - warmStarted < .seconds(3) {
            try await Task.sleep(for:.milliseconds(40))
        }
        let warmIdentity = s.dialog.identity
        let sentAt = clock.now
        s.sendMessage(request,on:m)
        var seenBusy = false
        var phases:[[String:Any]] = []
        var lastStep = ""
        while clock.now - sentAt < .seconds(440) {
            if s.busy { seenBusy = true }
            if !s.step.isEmpty, s.step != lastStep {
                lastStep = s.step
                let elapsed = (clock.now - sentAt).components
                phases.append(["phase":lastStep,"elapsedMs":elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000])
            }
            if !s.busy && (seenBusy || s.problem != nil) { break }
            try await Task.sleep(for:.milliseconds(40))
        }

        let reply = s.currentMessage
        let board = s.board
        let rows = board?.rows ?? []
        let timing = s.dialog.lastTimings
        let selections = rows.map { row -> [String:Any] in
            ["text":row.text,"reason":(row.reason as Any?) ?? NSNull(),
             "startSeconds":row.candidate.start,"endSeconds":row.candidate.end,
             "startTimecode":Timecode.full(row.candidate.start,fps:base.fps),
             "endTimecode":Timecode.full(row.candidate.end,fps:base.fps),
             "frames":row.frames.map { ["start":$0.lowerBound,"endExclusive":$0.upperBound] }]
        }
        let sameTimeline = m.project == base && m.cutStamp == stamp
        let warmReused = warmIdentity != nil && s.dialog.identity == warmIdentity
        let timingReport:[String:Any] = [
            "localConnectionSeconds":(timing.connection as Any?) ?? NSNull(),
            "sendToReadySeconds":(timing.ready as Any?) ?? NSNull(),
            "sendToAcknowledgementSeconds":(timing.acknowledged as Any?) ?? NSNull(),
            "sendToFirstToolSeconds":(timing.firstTool as Any?) ?? NSNull()
        ]
        var report:[String:Any] = [
            "original":raw,"submitted":request,"reply":reply.reply,"rows":selections,
            "steps":phases,"timings":timingReport,"warmConnectionReused":warmReused,
            "dialogLaunches":s.dialog.launches,"completedTurns":s.dialog.completed,
            "selectionKeptTimeline":sameTimeline,"sourceFPS":source.fps,"timelineFPS":base.fps
        ]
        if let trace = reply.trace { report["trace"] = try JSONSerialization.jsonObject(with:JSONEncoder().encode(trace)) }
        if let problem = s.problem { report["problem"] = problem }

        var failure:Error?
        do {
            guard !s.busy, seenBusy, s.problem == nil else {
                s.cancel()
                throw MCPToolError("Codex did not complete the replay turn")
            }
            guard let board, !rows.isEmpty, sameTimeline, reply.trace != nil,
                  s.dialog.completed == 1, s.draft == nil, s.arrangement == nil,
                  rows.allSatisfy({ $0.item.selection.assetID == source.id }) else {
                throw MCPToolError("Expected verified quotes from the referenced source in an unchanged timeline")
            }
            for row in rows {
                try s.listen(row.id,on:m)
                let previewed = m.interviewMonitor != nil && s.listening == row.id && m.project == base
                m.stopInterviewPreview()
                guard previewed else { throw MCPToolError("Quote audition was unavailable") }
            }
            report["previewed"] = true
            report["previewCount"] = rows.count
            try await s.place(board.order,on:m,at:0)
            let produced = m.project.clips.filter { $0.kind == .video }
            let inserted = produced.count >= rows.count && produced.allSatisfy { $0.assetID == source.id }
            report["inserted"] = inserted
            guard inserted else { throw MCPToolError("Selecting Add did not insert the referenced quotes") }
            s.undoPlacement(on:m)
            let undoStarted = clock.now
            while m.project != base && clock.now - undoStarted < .seconds(10) {
                try await Task.sleep(for:.milliseconds(40))
            }
            report["undone"] = m.project == base
            guard m.project == base else { throw MCPToolError("Undo did not restore the scratch timeline") }
        } catch {
            report["checkFailure"] = InterviewSession.message(error)
            failure = error
        }

        let staging = resultURL.deletingLastPathComponent().appendingPathComponent(".quote-replay-"+UUID().uuidString)
        defer { try? files.removeItem(at:staging) }
        let bytes = try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
        guard files.createFile(atPath:staging.path,contents:bytes,attributes:[.posixPermissions:0o600]) else {
            throw MCPToolError("Could not write the private replay result")
        }
        try files.moveItem(at:staging,to:resultURL)
        TestRuntime.verify()
        if let failure { throw failure }
        log("AGENT QUOTES REPLAY PASS (silent audition, insertion and undo)")
    }
}
