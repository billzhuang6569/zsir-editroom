import Foundation
import QuartzCore
import Speech

/// Opt-in comparison against copies of the local 46A fixtures. The CLI does not
/// receive the interview data. No source project or media file is ever written.
extension SelfTest {
    static func studioCases(_ folder:URL, to root:URL) async throws {
        let args = CommandLine.arguments
        let fm = FileManager.default
        let voice = args.contains("--voice46")
        if voice {
            guard #available(macOS 26,*),let language = await Transcripts.resolve().locale,
                  await SpeechTranscriber.installedLocales.contains(where:{$0.identifier == language.identifier}) else {
                throw MCPToolError("A matching installed speech model is required for this offline test.")
            }
        }
        let out = root.appendingPathComponent(voice ? "offline" : "comparison")
        try fm.createDirectory(at:out,withIntermediateDirectories:true)
        let sourceFiles = try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil).filter {
            $0.pathExtension == "room"
        }.sorted{$0.lastPathComponent < $1.lastPathComponent}
        guard !sourceFiles.isEmpty else { throw MCPToolError("No local sample projects found.") }
        for (index,file) in sourceFiles.enumerated() {
            let raw = try Data(contentsOf:file)
            let old = try JSONDecoder().decode(SavedDocument.self,from:raw)
            let p = old.project
            let legacy = CaptionLayout.legacyBlocks(p){_ in nil}
            let oldBlocks = CaptionLayout.blocks(p){_ in nil}
            let visible = oldBlocks.map { block -> CaptionBlock in
                var row = block
                row.trackID = nil
                row.cueKey = nil
                return row
            }
            let count = p.captionedClips.reduce(0){$0+($1.captionTake?.words.count ?? 0)}
            let name = "case\(index+1)"
            let m = EditorModel(slot:UUID().uuidString,background:true)
            defer { m.forgetSlot() }
            let sourceStamps = p.assets.map { MediaStore.FileStamp($0.url.path) }
            guard !oldBlocks.isEmpty,count > 0,sourceStamps.allSatisfy({$0 != nil}),
                  old.version == 1 && old.library?.valid == true else { throw MCPToolError("Sample \(name) unavailable") }
            m.load(p,url:nil,library:old.library,edits:old.edits)
            try verifyStudio(visible == legacy && m.captionBlocks == oldBlocks && Set(oldBlocks.map(\.id)).count == oldBlocks.count,"\(name) 46A visible text, timing, identity preserved at open")
            let before = CACurrentMediaTime()
            let isOriginal = p.captionedClips.count == 1 && p.clips.count == 2
            if voice && isOriginal {
                for _ in 0..<250 {
                    if p.assets.allSatisfy({m.media.soundURL($0.id) != nil}) { break }
                    try await Task.sleep(for:.milliseconds(40))
                }
                var ref = CaptionReference()
                ref.service = .device
                try await m.performRecognition(targets:p.mixTargets,retry:true,reference:ref)
                try verifyStudio(m.project.previousCaptions != nil,"\(name) on-device recognition with previous take")
            } else if isOriginal {
                guard let take = p.captionedClips.first?.captionTake else { throw MCPToolError("No original take") }
                try m.commitCaptionMix(take.words,targets:p.mixTargets,retry:true,reference:CaptionReference())
            } else {
                // A cut has multiple occurrences of the same take. Opening it must
                // preserve the prior assembly rather than rebuilding it from scratch.
                let copy = out.appendingPathComponent(name+".room")
                try PreparedCutFile.save(SavedDocument(project:p,library:old.library,edits:old.edits),to:copy,named:true)
                let reopened = try JSONDecoder().decode(SavedDocument.self,from:Data(contentsOf:copy))
                let rows = CaptionLayout.blocks(reopened.project){_ in nil}
                try verifyStudio(oldBlocks == rows && old.edits == reopened.edits && old.library == reopened.library,
                                 "\(name) cross-slot legacy short cut and history read back")
                continue
            }
            let now = m.captionBlocks
            let doc = m.contentDocument(nil)
            let elapsed = CACurrentMediaTime()-before
            let takeWords = m.project.captionedClips.flatMap { $0.captionTake?.words ?? [] }
            let audio = takeWords.map(\.text).joined()
            let screen = now.map(\.text).joined()
            let manuscript = doc.text(doc.whole)
            let prior = oldBlocks.map(\.text).joined()
            let uninterrupted = zip(now,now.dropFirst()).allSatisfy{$0.end <= $1.start + 1e-7}
            try verifyStudio(!now.isEmpty && uninterrupted && now.allSatisfy{$0.start >= 0 && $0.start < $0.end && $0.end <= p.duration+0.001},
                             "\(name) no illegal time windows")
            func key(_ t:String) -> String {
                String(t.lowercased().filter{$0.isNumber || $0.isLetter})
            }
            let ref = key(audio),display = key(screen),body = key(manuscript)
            // Reuse this exact take. The two variants test only reference-aware
            // post-processing. They are not independent ground truth for ASR.
            let sheet = CaptionReference("AI、Prompt、Robotaxi、SkillHub、Claude Code")
            let script = CaptionReference(audio+"。测试用未读句子，禁止把这句写入字幕。")
            for (kind,reference) in [("terms",sheet),("script",script)] {
                let stage = try EditorModel.stageMix(takeWords,targets:p.mixTargets,retry:true,reference:reference,base:p,
                                                     prior:p.captionRevision{_ in nil}).0
                let mapped = CaptionLayout.blocks(stage){_ in nil}
                let notes = ContentDocument(stage,assetID:nil){_ in nil}
                let suggestions = reference.comparisons(in:stage,targets:p.mixTargets)
                try verifyStudio(key(mapped.map(\.text).joined()) == ref && key(notes.text(notes.whole)) == ref &&
                                 stage.captionedClips.flatMap({$0.captionSheet ?? []}).allSatisfy({$0.proposal == nil}) &&
                                 zip(mapped,mapped.dropFirst()).allSatisfy({$0.end <= $1.start + 1e-7}),
                                 "\(name) \(kind) reference retains evidence, local suggestions \(suggestions.count)")
            }
            func stats(_ rows:[CaptionBlock])->[String:Int] {
                ["n":rows.count, "short":rows.filter{$0.end-$0.start < 0.6}.count,
                 "single":rows.filter{key($0.text).count == 1}.count,
                 "fast":rows.filter{Double(key($0.text).count)/max(0.001,$0.end-$0.start)>12.5}.count,
                 "maxChars":rows.map{key($0.text).count}.max() ?? 0,
                 "screenFlags":zip(rows,rows.dropFirst()).filter { CaptionText.badChineseBoundary(after:CaptionLanguage.screen($0.text),before:CaptionLanguage.screen($1.text)) }.count,
                 "dangling":zip(rows,rows.dropFirst()).filter { pair in
                     let a = CaptionLanguage.screen(pair.0.text), b = CaptionLanguage.screen(pair.1.text)
                     return ["这个","那个","这些","那些","一些","一种","一位","一个","几个","一个很","每个","这一","那一","比较","更加","不能","为了","的话就"].contains(where:a.hasSuffix) ||
                         ["们","里安装","的问题","的话就","了吧","的吗","的一个"].contains(where:b.hasPrefix)
                 }.count,
                 "orphans":zip(rows,rows.dropFirst()).filter { CaptionText.badChineseBoundary(after:$0.text,before:$1.text) }.count]
            }
            let paragraphs = (doc.words.last?.paragraph ?? -1)+1
            let info:[String:Any] = ["old":stats(oldBlocks),"new":stats(now),"paragraphs":paragraphs,"seconds":p.duration,
                "oldLetters":key(prior).count,"sourceLetters":ref.count,"displayLetters":display.count,"manuscriptLetters":body.count,
                "sourceWords":takeWords.count,"preserved":ref == display && ref == body,
                "milliseconds":Int(elapsed*1000)]
            let bytes = try JSONSerialization.data(withJSONObject:info,options:[.sortedKeys])
            try bytes.write(to:out.appendingPathComponent(name+".json"),options:.atomic)
            log("46B sample \(name) "+String(decoding:bytes,as:UTF8.self))
            // Text stays with the local opt-in review artifacts, outside the app.
            let copy = out.appendingPathComponent(name+".room")
            m.saveForTest(to:copy)
            let saved = try JSONDecoder().decode(SavedDocument.self,from:Data(contentsOf:copy))
            let reopened = CaptionLayout.blocks(saved.project){_ in nil}
            let latest = try Data(contentsOf:file)
            try verifyStudio(reopened == now && raw == latest && sourceStamps == p.assets.map { MediaStore.FileStamp($0.url.path) },
                             "\(name) saved/reopened independently, media and source bytes untouched")
            try verifyStudio(ref == display && ref == body,"\(name) all letters and digits conserved in order")
            if let previous = m.project.previousCaptions {
                try verifyStudio(m.project.canRestore(previous),"\(name) previous take available")
                m.restorePreviousCaptions()
                try verifyStudio(m.captionBlocks == oldBlocks,"\(name) restore exactly as 46A")
            }
        }
    }
}


extension SelfTest {
    /// Opt-in local speech replay. Only WAVs in the specified directory are read.
    /// No agent, upload service, asset library or previous speech cache is used.
    static func studioCorpus(_ folder:URL,to dir:URL) async throws {
        guard #available(macOS 26,*),let language = await Transcripts.resolve().locale,
              await SpeechTranscriber.installedLocales.contains(where:{$0.identifier == language.identifier})
        else { throw MCPToolError("Cannot run offline. No matching installed speech model.") }
        let files = try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)
            .filter { $0.pathExtension.lowercased() == "wav" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !files.isEmpty else { throw MCPToolError("No WAV samples") }
        var combined = [Transcript.Word](),cursor = 0.0,successes = 0
        for (index,file) in files.enumerated() {
            let name = "speech-\(index+1)"
            let stamp = MediaStore.FileStamp(file.path)
            let began = CACurrentMediaTime()
            guard case .heard(let speech) = await Transcripts.transcribe(file), !speech.words.isEmpty else {
                log("46B corpus \(name) no speech or recognizer unavailable")
                continue
            }
            guard stamp != nil,stamp == MediaStore.FileStamp(file.path) else { throw MCPToolError("Source changed") }
            let duration = speech.words.last!.end+0.5
            let elapsed = CACurrentMediaTime()-began
            try JSONEncoder().encode(speech).write(to:dir.appendingPathComponent(name+".json"),options:.withoutOverwriting)
            try evaluateSpeech(name,speech.words,seconds:duration,recognition:elapsed)
            successes += 1
            combined.append(contentsOf:speech.words.map { word in
                var shifted = word
                shifted.start += cursor; shifted.end += cursor
                return shifted
            })
            cursor += duration + 1
        }
        try verifyStudio(successes > 0,"offline speech produced a testable result")
        if cursor > 3600 { try evaluateSpeech("combined",combined,seconds:cursor,recognition:0) }
        log("46B corpus usable \(successes)/\(files.count) \(language.identifier)")
    }

    static func evaluateSpeech(_ name:String,_ words:[Transcript.Word],seconds:Double,recognition:Double) throws {
        let a = MediaAsset(path:"/disposable/speech.wav",name:"Speech",kind:.audio,duration:seconds,width:0,height:0,fps:30,hasAudio:true)
        var source = Project()
        source.assets = [a]
        source.clips = [Clip(trackID:source.audioTracks[0].id,kind:.audio,assetID:a.id,start:0,duration:seconds)]
        let history = source.captionRevision{_ in nil}
        let legacy = try EditorModel.stageMix(words,targets:source.mixTargets,retry:true,reference:nil,base:source,prior:history).0
        let old = CaptionLayout.blocks(legacy){_ in nil}
        let began = CACurrentMediaTime()
        let next = try EditorModel.stageMix(words,targets:source.mixTargets,retry:true,reference:CaptionReference(),base:source,prior:history).0
        let rows = CaptionLayout.blocks(next){_ in nil}
        let doc = ContentDocument(next,assetID:nil){_ in nil}
        func key(_ s:String)->String { String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }
        let reference = key(words.map(\.text).joined())
        let text = key(rows.map(\.text).joined()), manuscript = key(doc.text(doc.whole))
        let before = old.filter { $0.end-$0.start<0.6 }.count
        let after = rows.filter { $0.end-$0.start<0.6 }.count
        let ms = Int((CACurrentMediaTime()-began)*1000)
        log("46B corpus \(name) duration=\(Int(seconds)) ASRms=\(Int(recognition*1000)) words=\(words.count) source=\(reference.count) screen=\(text.count) document=\(manuscript.count) old=\(old.count) new=\(rows.count) short=\(before)->\(after) layoutMs=\(ms)")
        try verifyStudio(!rows.isEmpty && rows.allSatisfy { $0.start >= 0 && $0.end > $0.start && $0.end <= seconds+0.001 }
                         && zip(rows,rows.dropFirst()).allSatisfy { $0.end <= $1.start+1e-7 },"\(name) corpus times")
        try verifyStudio(text == reference && manuscript == reference,"\(name) corpus text conserved")
    }
}
