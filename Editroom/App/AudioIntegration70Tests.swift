import AVFoundation
import Foundation

extension SelfTest {
    static func verifyAudioIntegration70(_ url:URL) async throws {
        let cache = Transcripts.shared
        let media = MediaStore(audioCacheDirectory:url.deletingLastPathComponent(),warmImportedMedia:false)
        guard var asset = await media.importFile(url), let streams = media.runtimes[asset.id]?.audioStreams,
              streams.count == 2 else { throw MCPToolError("Need two streams") }
        let first = streams[0].id, second = streams[1].id
        func speech(_ text:String) -> Transcript {
            Transcript(words:[.init(start:1,end:2,text:text)],language:"")
        }
        cache.install(speech("First"),for:url,audioStreamID:first)
        cache.install(speech("Second"),for:url,audioStreamID:second)
        defer { cache.forget(url) }
        for disk in [false,true] {
            if disk { cache.forget(url); cache.registerFirstStream(first,for:url) }
            try verifyStudio(cache.transcript(for:url)?.text == "First" &&
                             cache.transcript(for:url,audioStreamID:first)?.text == "First" &&
                             cache.transcript(for:url,audioStreamID:second)?.text == "Second" &&
                             cache.transcript(for:url,audioStreamID:Int32.max) == nil,
                             "stream separation and legacy lookup on " + (disk ? "disk":"memory"))
        }
        asset.audioStreamID = second
        var p = Project()
        p.assets = [asset]
        let track = p.audioTracks[0].id
        p.clips = [Clip(trackID:track,kind:.audio,assetID:asset.id,start:0,duration:4),
                   Clip(trackID:track,kind:.audio,assetID:asset.id,audioStreamID:second,start:4,duration:4)]
        let model = EditorModel(slot:UUID().uuidString,background:true,auditionMedia:media)
        model.mutate { $0 = p }
        let doc = model.contentDocument(nil)
        try verifyStudio(doc.words.map(\.text) == ["First","Second"],"timeline transcript reads occurrences independently")
        let quote = ContentSelection(assetID:asset.id,start:1,end:2)
        let held = ContentEdit.Part(selection:quote,capturedSound:.stream(first))
        let historical = try ContentEdit(p,parts:[held],at:8)
        let placed = model.withSourceCaptions(historical.clips,in:p)
        let sound = placed.first { $0.kind == .audio }
        try verifyStudio(sound?.audioStreamID == first, "historical card keeps its original audio after a default switch")
        // The caption generator restores a sentence-final period on this English fixture.
        try verifyStudio(sound?.captionTake?.words == [.init(start:1,end:2,text:"First.")],
                         "historical card carries the original words, restored punctuation and times")
        let mentions = [AgentReference(asset)]
        let harness = AgentHarness(AgentTurnContext(model,references:mentions),id:UUID())
        let captured = model.project
        let args = ["mention":"@ref1"]
        let audio = try harness.inspectAudio("inspect_audio",args,on:model)
        let report = try harness.inspectAudio("inspect_coverage",args,on:model)
        let entries = (audio["audio"] as? [[String:Any]])?.first?["streams"] as? [[String:Any]]
        try verifyStudio(entries?.count == 2 && entries?.last?["selected"] as? Bool == true &&
                         report["clock"] as? String == "source" && report["version"] != nil &&
                         JSONSerialization.isValidJSONObject(audio) && captured == model.project,
                         "Agent sees the bound stream and coverage without editing")
        do {
            _ = try harness.inspectAudio("inspect_audio",["mention":"@ref2"],on:model)
            throw CocoaError(.fileReadCorruptFile)
        } catch is MCPToolError { log("unbound reference rejected") }
        let wav = try await DoubaoLocalAudioPreparer.withWorkspace(in:url.deletingLastPathComponent()) { dir in
            let file = try await DoubaoLocalAudioPreparer.prepare(assetURL:url,audioStreamID:second,in:dir)
            let reader = try AVAudioFile(forReading:file)
            guard let pcm = AVAudioPCMBuffer(pcmFormat:reader.processingFormat,frameCapacity:16000) else { throw MCPToolError("PCM") }
            try reader.read(into:pcm)
            guard let samples = pcm.floatChannelData?[0] else { throw MCPToolError("PCM") }
            var crossings = 0
            for i in 1..<Int(pcm.frameLength) where samples[i-1] <= 0 && samples[i] > 0 { crossings += 1 }
            try verifyStudio(abs(crossings-880)<15,"local speech preparation selects 880 Hz")
            return file
        }
        try verifyStudio(!FileManager.default.fileExists(atPath:wav.deletingLastPathComponent().path),"temporary speech workspace removed")
        if let folder = ProcessInfo.processInfo.environment["EDITROOM_AUDIO_SAMPLES"] {
            let files = try FileManager.default.contentsOfDirectory(at:URL(fileURLWithPath:folder),includingPropertiesForKeys:nil)
            var counts:[Int] = []
            for file in files where ["mp4","mov","m4v"].contains(file.pathExtension.lowercased()) {
                guard let (runtime,info) = await MediaStore.probe(file) else { throw MCPToolError("Sample probe") }
                counts.append(runtime.audioStreams.count)
                for stream in runtime.audioStreams {
                    let item = SourceAudioPlayback.item(runtime,streamID:stream.id,duration:min(5,info.duration))
                    let tracks = try await item?.asset.loadTracks(withMediaType:.audio)
                    let segments = try await tracks?.first?.load(.segments)
                    let ids = segments?.compactMap { ($0 as? AVCompositionTrackSegment)?.sourceTrackID }.filter { $0 != 0 }
                    try verifyStudio(tracks?.count == 1 && ids?.first == stream.id,
                                     "sample \(Int(info.fps.rounded())) fps: selected track \(stream.id) alone in preview")
                }
            }
            try verifyStudio(counts.contains(3) && counts.contains(1),"three-track and single-track samples")
        }
    }
}
