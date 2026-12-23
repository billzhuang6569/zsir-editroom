import Foundation
import AVFoundation

extension SelfTest {
    static func verifyDelivery(_ p:Project,dir:URL) async throws {
        var short = p
        short.width = 640
        short.height = 360
        short.fps = 30000.0 / 1001
        for i in short.clips.indices { short.clips[i].duration = 75 / short.fps }
        let all = try CaptionDelivery(short,projectID:"studio46"){_ in nil}
        log("46B package \(all.package.frames)f \(all.lanes.map{$0.manifest.cues.map {[$0.startMilliseconds,$0.endMilliseconds]}})")
        let folder = CaptionDelivery.unusedFolder(beside:dir.appendingPathComponent("Three"))
        let movie = CommandLine.arguments.contains("--export46")
        try verifyStudio(all.count == 3 && all.lanes.count == 3 && all.package.frames == 75 &&
                         all.current(0).isEmpty && all.current(1).count == 3 && all.current(2.4).isEmpty,
                         "all visible tracks share 75-frame 30000/1001 overlay, no ghost frames")
        try await all.write(folder:folder,movie:movie)
        let files = FileManager.default
        let shot = try files.contentsOfDirectory(atPath:folder.path)
        let ass = try String(contentsOf:folder.appendingPathComponent("captions.ass"),encoding:.utf8)
        let rows = ass.split(separator:"\n")
        try verifyStudio(shot.filter{$0.hasSuffix(".srt")}.count == 3 &&
                         rows.filter{$0.hasPrefix("Style:")}.count == 3 &&
                         rows.filter{$0.hasPrefix("Dialogue:")}.count == 3 &&
                         rows.filter{$0.hasPrefix("[Events]")}.count == 1 &&
                         all.lanes.allSatisfy { ass.contains("Style: "+$0.label+",") &&
                             ass.contains($0.manifest.cues[0].text) },
                         "per-lane SRT, named ASS styles, all texts and native manifest")
        let original = try Data(contentsOf:folder.appendingPathComponent("captions.json"))
        let overwrite:Void? = try? await all.write(folder:folder,movie:false)
        let repeated = try Data(contentsOf:folder.appendingPathComponent("captions.json"))
        try verifyStudio(overwrite == nil && original == repeated,"existing delivery preserved")
        var hidden = short
        let top = all.lanes[0].track.id
        hidden.editTrack(top) { $0.hidden = true }
        let two = try CaptionDelivery(hidden,projectID:"studio46"){_ in nil}
        let bad = try? CaptionDelivery(hidden,projectID:"studio46",tracks:[top]){_ in nil}
        try verifyStudio(two.lanes.count == 2 && two.lanes.allSatisfy{$0.track.id != top} && bad == nil,
                         "hidden tracks excluded, stale export rejected")
        if movie {
            try await verifyCaptionFrames(short,folder:folder,dir:dir)
            let asset = AVURLAsset(url:folder.appendingPathComponent("captions.mov"))
            let video = try await asset.loadTracks(withMediaType:.video)
            let audio = try await asset.loadTracks(withMediaType:.audio)
            let duration = try await asset.load(.duration)
            let formats = try await video.first?.load(.formatDescriptions)
            try verifyStudio(video.count == 1 && audio.isEmpty &&
                         formats?.first.map { CMFormatDescriptionGetMediaSubType($0) } == kCMVideoCodecType_AppleProRes4444 &&
                         abs(duration.seconds-2.5025)<0.0001,"ProRes 4444 with exact duration, no audio")
        }
    }

    /// Feed the same three-caption project through preview geometry, the actual
    /// MP4 compositor and the alpha writer. No screen recording permission.
    static func verifyCaptionFrames(_ p:Project,folder:URL,dir:URL) async throws {
        log("46B video load base")
        await BaseVideo.load()
        try verifyStudio(BaseVideo.track != nil,"packaged background available for gaps and audio-only movies")
        let preview = EditorModel(slot:UUID().uuidString,background:true)
        defer { preview.forgetSlot() }
        guard let input = p.assets.first,let fresh = await preview.media.importFile(input.url)
        else { throw MCPToolError("test source unavailable") }
        for (name,w,h) in [("Three",640,360),("Portrait",360,640),("Square",480,480)] {
            log("46B video \(name) begin")
            var shape = p
            shape.width = w; shape.height = h
            shape.assets = [fresh]
            for i in shape.clips.indices { shape.clips[i].assetID = fresh.id }
            preview.mutate { $0 = shape }
            let output = try CaptionDelivery(shape,projectID:"frame-test"){_ in nil}
            let dest = name == "Three" ? folder : CaptionDelivery.unusedFolder(beside:dir.appendingPathComponent(name))
            if dest != folder { try await output.write(folder:dest,movie:true) }
            for f in [0,8,9,30,60,61,74] {
                let t = Double(f)/shape.fps
                let onScreen = preview.visibleCaptionBoxes(at:t)
                let delivered = CaptionStack.compose(output.current(t).map(\.layer),output:CGSize(width:w,height:h))
                guard onScreen.map(\.glyph) == delivered.map(\.glyph),
                      delivered.count == ((9...60).contains(f) ? 3 : 0),
                      delivered.allSatisfy({ !$0.conflict && $0.glyph.minX >= 0 && $0.glyph.maxX <= CGFloat(w) &&
                        $0.glyph.minY >= 0 && $0.glyph.maxY <= CGFloat(h) }) else { throw MCPToolError("\(name) mismatch on frame \(f)") }
            }
            // Retain just the audible source on a black matte so ffmpeg can
            // independently compare burned glyph positions to the alpha mask.
            shape.clips.removeAll { $0.kind == .video }
            for i in shape.clips.indices { shape.clips[i].linkID = nil }
            log("46B video \(name) encoding MP4")
            let writer = Exporter()
            let target = dir.appendingPathComponent(name+"-burn.mp4")
            writer.start(project:shape,media:preview.media,settings:ExportSettings(),url:target)
            log("46B video \(name) writer state \(writer.state)")
            for k in 0..<400 {
                if writer.state != .running { break }
                try await Task.sleep(for:.milliseconds(50))
                if k % 100 == 99 { log("46B encoding \(name) \(writer.progress)") }
            }
            if writer.state == .running { writer.cancel(); throw MCPToolError("MP4 test timed out \(name)") }
            guard case .done = writer.state else { throw MCPToolError("MP4 failed \(writer.state)") }
            try verifyStudio(FileManager.default.fileExists(atPath:target.path),"\(name) preview, burn and alpha share the same frame geometry")
        }
    }
}
