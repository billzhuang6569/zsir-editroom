import AVFoundation
import CryptoKit
import Speech
import Security

extension SelfTest {
    /// Verify single-take comparison projects from an unpacked build without
    /// replaying sound, sending the recording again or logging the interview.
    static func verifySpeechBook(_ url:URL) throws {
        let raw = try Data(contentsOf:url)
        let file = try JSONDecoder().decode(SavedDocument.self,from:raw)
        guard TestRuntime.background,let book = file.library,book.valid,book.timelines.count > 1,
              file.project.assets.count == 1,let asset = file.project.assets.first,asset.url.isFileURL,
              let stamp = MediaStore.FileStamp(asset.url.path) else { throw MCPToolError("Missing local comparison") }
        let editor = EditorModel(slot:UUID().uuidString,background:true)
        defer { editor.forgetSlot() }
        editor.load(file.project,url:nil,library:book,edits:file.edits)
        func letters(_ s:String)->String { s.lowercased().filter{ $0.isNumber || $0.isLetter } }
        for (index,tab) in (book.timelines + [book.current]).enumerated() {
            editor.switchTimeline(tab.slot)
            let p = editor.project,rows = editor.captionBlocks
            let doc = ContentDocument(p,assetID:nil){ _ in nil }
            let export = try CaptionDelivery(p,projectID:editor.cutStamp.projectID) { _ in nil }
            guard editor.book.current.slot == tab.slot,p.assets.map(\.id) == [asset.id],
                  p.captionedClips.count == 1,let take = p.captionedClips.first?.captionTake,
                  !rows.isEmpty,rows.allSatisfy({$0.start >= 0 && $0.end > $0.start && $0.end <= p.duration+0.001}),
                  zip(rows,rows.dropFirst()).allSatisfy({$0.end <= $1.start+0.000001}),
                  export.lanes.count == 1,let lane = export.lanes.first,
                  lane.manifest.cues.map(\.text) == rows.map(\.text) else { throw MCPToolError("Invalid comparison lane") }
            let heard = letters(take.words.map(\.text).joined())
            guard !heard.isEmpty, heard == letters(rows.map(\.text).joined()), heard == letters(doc.text(doc.whole))
                else { throw MCPToolError("Unexpected change to spoken words") }
            let srt = ZsirSubtitleExport.srt(lane.manifest.cues)
            let digest = SHA256.hash(data:Data(srt.utf8)).map { String(format:"%02x",$0) }.joined()
            log("PASS timeline \(index+1) rows \(rows.count) paragraphs \(Set(doc.words.map(\.paragraph)).count) SRT \(digest)")
        }
        try verifyStudio(try Data(contentsOf:url) == raw && MediaStore.FileStamp(asset.url.path) == stamp,
                         "source and comparison document unchanged")
    }
}

/// Live provider acceptance, separate from offline self-tests. Mac Dev only.
/// No window, project, cached transcript, microphone or public upload service.
/// One explicit source, one private workspace and at most two direct requests.
@MainActor
enum SpeechComparison {
    static func run(_ args:[String]) async -> Int32 {
        guard Bundle.main.bundleIdentifier == "com.billzhuang.zsir.editroom.dev",
              !args.contains("--selftest"),args.count == 3 || args.count == 5,
              args[1] == "--send-audio-to-doubao",args.count == 3 || args[3] == "--send-terms" else {
            SelfTest.log("Usage: --compare-speech FILE --send-audio-to-doubao NEW_DIRECTORY [--send-terms TERM_FILE]")
            return 2
        }
        let url = URL(fileURLWithPath:args[0]).resolvingSymlinksInPath()
        let output = URL(fileURLWithPath:args[2],isDirectory:true)
        let fm = FileManager.default
        guard let stamp = MediaStore.FileStamp(url.path), !fm.fileExists(atPath:output.path) else {
            SelfTest.log("A readable recording and a new output directory are required.")
            return 2
        }
        var work:URL?
        defer {
            if let work {
                var info = stat()
                SelfTest.log(lstat(work.path,&info) == -1 && errno == ENOENT
                             ? "PASS temporary audio directory removed (ENOENT)" : "FAIL temporary audio cleanup unverified")
            }
        }
        do {
            var runs:[(String,[String])] = [("doubao",[])]
            if args.count == 5 {
                let value = try String(contentsOfFile:args[4],encoding:.utf8)
                let list = CaptionReference(value)
                guard !list.isScript,!list.terms.isEmpty,list.terms.count <= 40,
                      list.terms.allSatisfy({ $0.count <= 32 }) else {
                    SelfTest.log("Use a short term list. Manuscripts are not accepted for upload.")
                    return 2
                }
                runs.append(("hints",list.terms))
            }
            guard #available(macOS 26,*),let locale = await Transcripts.resolve().locale,
                  await SpeechTranscriber.installedLocales.contains(where:{$0.identifier == locale.identifier}) else {
                SelfTest.log("Install the selected on-device speech language first.")
                return 2
            }
            let asset = AVURLAsset(url:url)
            let duration = try await asset.load(.duration).seconds
            guard duration.isFinite,duration > 0,duration <= 2_600,
                  try await asset.loadTracks(withMediaType:.audio).count == 1 else {
                SelfTest.log("The direct comparison requires one audio stream within a single 80 MB WAV.")
                return 2
            }
            try fm.createDirectory(at:output,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            // A background comparison may use an existing grant only. This CLI process exits after the test.
            guard SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else {
                throw DoubaoASRError.keyAccess
            }
            guard DoubaoAPIKeyStore.configured() else { throw DoubaoASRError.missingAPIKey }
            SelfTest.log("Waiting for access to the Editroom Doubao Speech key.")
            guard let key = DoubaoAPIKeyStore.read()?.trimmingCharacters(in:.whitespacesAndNewlines),
                  !key.isEmpty else { throw DoubaoASRError.keyAccess }
            var timings:[String:Double] = [:]
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            try await DoubaoLocalAudioPreparer.withWorkspace(in:output) { folder in
                work = folder
                let wav = try await DoubaoLocalAudioPreparer.prepare(assetURL:url,in:folder)
                let count = try wav.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
                guard count > 44,count <= 80*1024*1024 else { throw DoubaoASRError.localFileTooLarge }
                func digest() throws -> String {
                    SHA256.hash(data:try Data(contentsOf:wav,options:.mappedIfSafe)).map{ String(format:"%02x",$0) }.joined()
                }
                let checksum = try digest()
                try Data(checksum.utf8).write(to:output.appendingPathComponent("mixed.sha"))
                @MainActor func save(_ t:Transcript,_ name:String,_ start:Double) throws {
                    guard !t.words.isEmpty, MediaStore.FileStamp(url.path)==stamp,try digest()==checksum else {
                        throw MCPToolError("missing speech or changed input")
                    }
                    timings[name] = ProcessInfo.processInfo.systemUptime-start
                    try enc.encode(t).write(to:output.appendingPathComponent(name+".json"),options:.atomic)
                    SelfTest.log("PASS \(name) \(t.words.count) timed tokens, same PCM")
                }
                SelfTest.log("Prepared \(count) bytes of mono audio. Starting on-device recognition.")
                let start = ProcessInfo.processInfo.systemUptime
                guard case .heard(let local) = await Transcripts.transcribe(wav) else { throw MCPToolError("on-device recognition failed") }
                try save(local,"local",start)
                for (name,terms) in runs {
                    try Task.checkCancellation()
                    TestRuntime.verify()
                    let config = DoubaoASRConfiguration(apiKey:key,language:"",hotwords:terms)
                    SelfTest.log("Direct Doubao request with \(terms.count) authorized terms")
                    let start = ProcessInfo.processInfo.systemUptime
                    let result = try await DoubaoASRClient(configuration:config).recognize(localAudioURL:wav,format:"wav")
                    try save(result.nativeTranscript,name,start)
                    try enc.encode(result).write(to:output.appendingPathComponent(name+"-utterances.json"),options:.atomic)
                }
            }
            try enc.encode(timings).write(to:output.appendingPathComponent("seconds.json"),options:.atomic)
            SelfTest.log("PASS direct speech comparison. No intermediate hosting.")
            return 0
        } catch let e as DoubaoASRError {
            SelfTest.log("FAIL \(e.localizedDescription)")
        } catch let e as URLError {
            SelfTest.log("FAIL network \(e.errorCode)")
        } catch {
            SelfTest.log("FAIL \(type(of:error)) \((error as NSError).code)")
        }
        return 1
    }
}

extension SelfTest {
    /// Real, local-only acceptance on an explicitly supplied file. Exercise the
    /// production scope/render path, never log the interview or publish its text.
    static func checkLocalSpeech(_ movie:URL) async throws {
        guard TestRuntime.background,#available(macOS 26,*),let locale = await Transcripts.resolve().locale,
              await SpeechTranscriber.installedLocales.contains(where:{$0.identifier == locale.identifier})
        else { throw MCPToolError("Install the speech language before local acceptance.") }
        let m = EditorModel(slot:UUID().uuidString,background:true)
        defer { m.forgetSlot() }
        guard let asset = await m.media.importFile(movie),asset.hasAudio else { throw MCPToolError("Missing test audio") }
        var p = Project()
        p.assets = [asset]
        p.clips = [Clip(trackID:p.audioTracks[0].id,kind:.audio,assetID:asset.id,start:0,duration:asset.duration)]
        m.mutate { $0 = p }
        let ref = CaptionReference("这次讨论「豆包工作」和「飞书」。示例校验词甲乙丙丁不会出现在口播中。")
        guard ref.service == .device && !ref.allowReview && !ref.allowTerms else { throw MCPToolError("Local only") }
        try await m.performRecognition(scope:.timeline,reference:ref)
        let rows = m.captionBlocks
        let doc = m.contentDocument(nil)
        let delivery = try CaptionDelivery(m.project,model:m)
        try verifyStudio(!rows.isEmpty && !doc.words.isEmpty && delivery.count == rows.count &&
            zip(rows,rows.dropFirst()).allSatisfy { $0.end <= $1.start+0.0001 } &&
            !doc.text(doc.whole).contains("示例校验词甲乙丙丁"),"T13 local reference, rows, content and export")
        log("T13 local \(rows.count) captions, \(Set(doc.words.map(\.paragraph)).count) paragraphs, \(doc.words.count) tokens")
        guard let middle = rows.dropFirst(rows.count/2).first else { throw MCPToolError("No usable row") }
        let base = m.project
        try await m.performRecognition(scope:.cues([middle.id]),reference:ref)
        try verifyStudio(m.project.clips == base.clips && m.project.sourceCaptions == base.sourceCaptions &&
            m.lastRecognitionResult?.ranges.count == 1 && (m.lastRecognitionResult?.ranges.first?.upperBound ?? asset.duration) < asset.duration,
            "T12 re-recognize one real cue, no overwrite")
        log("LOCAL SPEECH PASS")
    }
}
