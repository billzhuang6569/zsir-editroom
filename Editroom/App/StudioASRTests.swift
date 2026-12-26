import Foundation

/// Intercepts the direct audio path including the credential header and
/// serialized reference terms. This fixture can never open a real socket.
private final class SpeechFixture:URLProtocol {
    override class func canInit(with request:URLRequest) -> Bool { true }
    override class func canonicalRequest(for request:URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url,url.absoluteString == "https://openspeech.bytedance.com/api/v3/auc/bigmodel/recognize/flash",
              request.httpMethod == "POST",
              request.value(forHTTPHeaderField:"X-Api-Key") == "dummy",
              request.value(forHTTPHeaderField:"X-Api-Resource-Id") == "volc.bigasr.auc_turbo",
              request.value(forHTTPHeaderField:"X-Api-Sequence") == "-1" else {
            client?.urlProtocol(self,didFailWithError:URLError(.badURL)); return
        }
        let data:Data
        if let body = request.httpBody { data = body }
        else if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating:0,count:2048), bytes = Data()
            while bytes.count < 65_536 {
                let n = stream.read(&buffer,maxLength:buffer.count)
                guard n > 0 else { break }
                bytes.append(contentsOf:buffer.prefix(n))
            }
            data = bytes
        } else { data = Data() }
        let root = try? JSONSerialization.jsonObject(with:data) as? [String:Any]
        let body = root?["request"] as? [String:Any]
        let audio = root?["audio"] as? [String:Any]
        let context = (body?["corpus"] as? [String:String])?["context"] ?? ""
        let valid = audio?["url"] == nil && audio?["format"] as? String == "wav" &&
            audio?["data"] as? String == Data(repeating:0,count:128).base64EncodedString() &&
            body?["show_utterances"] as? Bool == true && context.contains("Atlas") &&
            !String(decoding:data,as:UTF8.self).contains("keep-this-private")
        let status = valid ? "20000000" : "45000010"
        let result = #"{"result":{"utterances":[{"text":"你好，Atlas！","additions":{"speaker":"speakerA"},"words":[{"text":"你好","start_time":0,"end_time":500},{"text":"Atlas","start_time":500,"end_time":1300}]}]}}"#
        let response = HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:["X-Api-Status-Code":status])!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(result.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// No request leaves this ephemeral URLSession. The call trace never contains
/// text, tokens, media URLs or multipart bodies.
private final class BridgeProtocol:URLProtocol {
    static let lock = NSLock()
    private static var history = [String]()
    static func trace() -> [String] {
        lock.lock();defer { lock.unlock() }
        let a = history;history.removeAll();return a
    }
    override class func canInit(with request:URLRequest) -> Bool { true }
    override class func canonicalRequest(for request:URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!, action = request.value(forHTTPHeaderField:"X-" + TanCut.legacyDisplayName + "-Action") ?? "none"
        let ticket = request.value(forHTTPHeaderField:"X-" + TanCut.legacyDisplayName + "-Receipt") ?? ""
        Self.lock.lock();Self.history.append(action);Self.lock.unlock()
        var payload:[String:String] = [:]
        if action == "capabilities", url.path != "/legacy" { payload["temporary_audio"] = "delete-and-verify-v1" }
        if action == "upload" { payload["url"] = "https://media.invalid/synthetic.wav" }
        if action == "status" { payload = ["receipt":ticket,"state":url.path == "/retained" ? "present" : "deleted"] }
        let response = HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",headerFields:["Content-Type":"application/json"])!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:try! JSONSerialization.data(withJSONObject:payload))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

extension SelfTest {
    static func verifyRecognition(_ project:Project,dir:URL) async throws {
        try verifyStudio(CaptionService.choices(hasStorage:false) == [.device,.flash] &&
                         CaptionService.choices(hasStorage:true) == [.device,.flash,.bridge] &&
                         !CaptionService.allCases.contains(where:{ $0.label.contains("上传桥") || $0.label.localizedCaseInsensitiveContains("bridge") }),
                         "recognition offers only usable storage choices in the editor and reference attachment")
        for mode in 0...2 {
            var folder:URL?, decoded:URL?, pieces:[URL] = []
            var outcome = -1
            do {
                try await DoubaoLocalAudioPreparer.withWorkspace(in:dir) { root in
                    folder = root
                    let file = root.appendingPathComponent("mix.wav")
                    decoded = file
                    try Data(repeating:0,count:192_044).write(to:file)
                    let splits = try DoubaoLocalAudioPreparer.segmentsIfNeeded(file,maxBytes:96_044,in:root)
                    pieces = splits.map(\.url)
                    if mode == 1 { throw DoubaoUploadError.noAudioTrack }
                    if mode == 2 { throw CancellationError() }
                }
                outcome = 0
            } catch DoubaoUploadError.noAudioTrack { outcome = 1 }
              catch is CancellationError { outcome = 2 }
            try verifyStudio(outcome == mode && pieces.count == 3 && folder != nil && decoded != nil &&
                ([folder!,decoded!]+pieces).allSatisfy{ !FileManager.default.fileExists(atPath:$0.path) },
                "no local recording, partial output or overlapping audio parts left after job \(mode)")
        }
        var ref = CaptionReference("TanCool，Claude Code，TanCool")
        ref.service = .flash
        let configuration = DoubaoASRConfiguration(apiKey:"dummy",language:"",hotwords:ref.hints)
        let bytes = try configuration.body(["format":"wav","data":"dummy"])
        let body = String(decoding:bytes,as:UTF8.self)
        try verifyStudio(!body.contains("corpus") && !body.contains("language") && !body.contains("TanCool"),"reference local by default and no conflicting language hint")
        ref.allowTerms = true
        ref.terms.removeFirst()
        let config = DoubaoASRConfiguration(apiKey:"dummy",language:"",hotwords:ref.hints)
        for audio in [["format":"wav","data":"dummy"],["format":"wav","url":"https://media.invalid/audio"]] {
            let json = try JSONSerialization.jsonObject(with:config.body(audio)) as! [String:Any]
            let request = json["request"] as! [String:Any], corpus = request["corpus"] as? [String:String]
            let data = Data((corpus?["context"] ?? "{}").utf8)
            let opts = try JSONSerialization.jsonObject(with:data) as? [String:[[String:String]]]
            try verifyStudio(opts?["hotwords"] == [["word":"Claude Code"]] && request["enable_auto_lang"] == nil,"only approved terms in corpus context")
        }
        let raw = #"{"result":{"text":"你好，世界！","utterances":[{"text":"你好，世界！","speaker":"guest","words":[{"start_time":0,"end_time":800,"text":"你好"},{"start_time":900,"end_time":1520,"text":"世界"}]}]}}"#
        let voice = try DoubaoASRResponseParser.parse(Data(raw.utf8)).nativeTranscript
        try verifyStudio(voice.words.map(\.text) == ["你好，","世界！"] && voice.words.last?.speaker == "guest","internal punctuation and speaker carried through")
        let local = dir.appendingPathComponent("test-audio.wav")
        try Data(repeating:0,count:128).write(to:local)
        defer { try? FileManager.default.removeItem(at:local) }
        let wire = URLSessionConfiguration.ephemeral
        wire.protocolClasses = [SpeechFixture.self]
        let test = URLSession(configuration:wire)
        defer { test.invalidateAndCancel() }
        var names = CaptionReference("项目名称是「Atlas」。keep-this-private。")
        names.service = .flash
        names.allowTerms = true
        let one = DoubaoASRClient(configuration:.init(apiKey:"dummy",language:"",hotwords:names.hints),session:test)
        let stored = try await one.recognize(localAudioURL:local).nativeTranscript
        try verifyStudio(stored.words.map(\.text) == ["你好，","Atlas！"] && stored.words.last?.end == 1.3 &&
                         stored.words.last?.speaker == "speakerA","isolated direct request carries only audio and authorized reference terms")
        let rejected = DoubaoASRClient(configuration:configuration,session:test)
        var handled = false
        do { _ = try await rejected.recognize(localAudioURL:local) }
        catch DoubaoASRError.requestFailed(let message) {
            handled = message.localizedCaseInsensitiveContains(ui("密钥","key")) && !message.contains("45000010")
        }
        try verifyStudio(handled,"provider rejection overrides a success-looking payload and offers a localized next step")
        let setup = URLSessionConfiguration.ephemeral
        setup.protocolClasses = [BridgeProtocol.self]
        let session = URLSession(configuration:setup)
        defer { session.invalidateAndCancel() }
        let isolated = dir.appendingPathComponent("TestReceipts")
        for name in ["normal","failure","legacy","retained","cancel"] {
            let bridge = try DoubaoHTTPSUploadBridge(endpoint:URL(string:"https://bridge.invalid/"+name)!,session:session,receiptRoot:isolated)
            var done = false,used = false
            do {
                _ = try await bridge.withTemporaryAudio(local) { url in
                    used = true
                    if name == "normal" {
                        let inFlight = await bridge.recover()
                        try verifyStudio(!inFlight,"cleanup respects an active job's exclusive receipt")
                    }
                    if name == "failure" { throw DoubaoASRError.timedOut }
                    if name == "cancel" { throw CancellationError() }
                    return url
                }
                done = true
            } catch {}
            let calls = BridgeProtocol.trace()
            let expected = name == "legacy" ? ["capabilities"] : ["capabilities","upload","delete","status"] + (name == "retained" ? ["delete","status"] : [])
            try verifyStudio(done == (name == "normal") && used == (name != "legacy") && calls == expected,"isolated bridge \(name), receipt and cleanup")
        }
        let bridge = try DoubaoHTTPSUploadBridge(endpoint:URL(string:"https://bridge.invalid/normal")!,session:session,receiptRoot:isolated)
        let interrupted = bridge.receipts.appendingPathComponent(UUID().uuidString)
        try Data().write(to:interrupted)
        let retained = DoubaoHTTPSUploadBridge.receiptFolder(URL(string:"https://bridge.invalid/retained")!,root:isolated)
        let recovered = await bridge.recover()
        try verifyStudio(recovered && !FileManager.default.fileExists(atPath:interrupted.path) &&
            BridgeProtocol.trace() == ["delete","status"] && DoubaoHTTPSUploadBridge.outstanding(retained).count == 1,
            "resume interrupted cleanup without re-upload or crossing bridge endpoints")
        let sample = ["今天","我们","坐在","这里","一起","聊聊","创业","经历"]
        var copy = project
        let words:[Transcript.Word] = sample.enumerated().map { (i,s) in
            let t = Double(i)*0.78
            return Transcript.Word(start:t,end:t+0.54,text:s)
        }
        let cue = SpeechCue(words:words,suppressPunctuation:true)
        copy.clips[0].captionSheet = [cue]
        let windows = CaptionReview.windows(copy,targets:[copy.clips[0].id])
        try verifyStudio(windows.first?.choices.contains(4) == true,"only safe review boundaries offered")
        let updated = try CaptionReview.validated([["id":cue.id,"after":4,"mark":"，"]],windows:windows,project:copy)
        try verifyStudio(updated.clips[0].captionSheet?.map(\.shown).joined() == sample.joined(),"review conserves all speech")
        var refused = false
        do { _ = try CaptionReview.validated([["id":cue.id,"after":4,"mark":"新话"]],windows:windows,project:copy) } catch { refused = true }
        try verifyStudio(refused && copy.clips[0].captionSheet == [cue],"review rejects injected text")
        if CommandLine.arguments.contains("--review46") {
            let (verified,count) = try await CaptionReview.run(copy,targets:[copy.clips[0].id])
            try verifyStudio(count == 1 && verified.clips[0].captionSheet?.map(\.shown).joined() == sample.joined(),"real Codex CLI constrained review")
        }
    }
}
