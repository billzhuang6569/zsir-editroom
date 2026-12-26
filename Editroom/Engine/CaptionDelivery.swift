import Foundation
import AVFoundation
import CoreImage

/// Immutable snapshot shared by the Export sheet and MCP. v1 remains a valid
/// single-track manifest. A v2 package carries ordered v1 lanes and native looks.
struct CaptionDelivery {
    struct Lane:Codable {
        let label:String
        let track:CaptionTrack
        let manifest:ZsirSubtitleOverlayManifest
    }
    struct Manifest:Codable {
        var schema = "zsir.subtitle-overlay.v2"
        var layout = "tancut.caption-stack.v1"
        let frames:Int64
        let tracks:[Lane]
        let losses:[String]
    }
    let package:Manifest
    let layers:[[CaptionLayer]]
    var lanes:[Lane] { package.tracks }
    var count:Int { lanes.reduce(0) { $0+$1.manifest.cues.count } }

    @MainActor init(_ p:Project,model:EditorModel,tracks:[UUID]? = nil,clips:Set<UUID> = []) throws {
        try self.init(p,projectID:model.cutStamp.projectID,tracks:tracks,clips:clips) { model.media.transcript($0.id, audioStreamID: $0.audioStreamID) }
    }
    @MainActor init(_ p:Project,projectID:String,tracks:[UUID]? = nil,clips:Set<UUID> = [],
                    transcript:(MediaAsset)->Transcript?) throws {
        let ids = tracks ?? p.captionTracks.filter{!$0.hidden}.map(\.id)
        guard Set(ids).count == ids.count, !ids.isEmpty, clips.isSubset(of:p.clips.map(\.id)) else {
            throw MCPToolError(ui("请选择有内容的可见字幕轨。","Select a visible track with captions."))
        }
        let duration = Int64((p.duration*1000).rounded())
        let rate = ZsirSubtitleFrameRate.from(p.fps)
        let frames = max(1,Int64((p.duration*p.fps).rounded()))
        var lanes = [Lane](),groups = [[CaptionLayer]]()
        var losses = [ui("SRT 只保留文字和时间，按轨分别输出。","SRT retains text and timing only. Each track is a separate file."),
                      ui("ASS 字体、折行、圆角、阴影和逐字效果可能不同。动态位置以每句开始时为准。","ASS fonts, wrapping, rounded boxes, shadows and word effects can differ. Positions are sampled at cue starts.")]
        for id in ids {
            guard let track = p.captionTracks.first(where:{$0.id == id}),!track.hidden else {
                throw MCPToolError(ui("所选轨已隐藏或不存在，请刷新后再导出。","A requested track is hidden or missing. Refresh the selection."))
            }
            let blocks = CaptionLayout.blocks(p,track:id,joined:clips.isEmpty,transcript:transcript)
                .filter { clips.isEmpty || clips.contains($0.clipID) }
            if blocks.isEmpty {
                if tracks != nil { throw MCPToolError(ui("「\(track.name)」没有可导出的字幕。","No captions to export for \(track.name).")) }
                losses.append(ui("空轨「\(track.name)」已跳过。","Skipped empty track \(track.name)."))
                continue
            }
            let readiness = CaptionReadiness(blocks)
            try readiness.requireSource(track.name)
            if let warning = readiness.warning {
                losses.append("\(track.name) · \(warning)" + ui("。已保留当前可见文字。",". Current text was kept."))
            }
            let cues = blocks.map { block in
                ZsirSubtitleCue(id: block.id,
                                startMilliseconds: Int64((block.start * 1_000).rounded()),
                                endMilliseconds: Int64((block.end * 1_000).rounded()),
                                text: block.text,
                                words: block.words.map {
                                    ZsirSubtitleWord(startMilliseconds: Int64(($0.start * 1_000).rounded()),
                                                     endMilliseconds: Int64(($0.end * 1_000).rounded()), text: $0.text)
                                })
            }
            var style = ZsirSubtitleStyle()
            style.fontFamily = track.style.fontName ?? "system"
            style.fontSize = Int(track.style.size.rounded())
            style.bold = track.style.isBold
            style.tracking = track.style.tracking ?? 0
            style.textColor = MCPTools.hex(track.style.textColor)
            style.highlightColor = MCPTools.hex(track.style.highlightColor)
            style.outlineColor = MCPTools.hex(track.style.outlineColor)
            style.outline = track.style.outline
            style.outlineWidth = track.style.outline ? 3 : 0
            style.shadow = track.style.showsShadow
            style.shadowColor = MCPTools.hex(track.style.shadow?.color ?? RGBA.black)
            style.shadowOpacity = track.style.shadow?.opacity ?? 0.6
            style.alignment = track.style.alignment.rawValue
            style.positionX = track.style.across
            style.positionY = track.style.y
            style.reveal = track.style.reveals
            style.highlight = track.style.highlight
            style.shadowBlur = track.style.shadow?.blur ?? 14
            style.shadowSpread = track.style.shadow?.spread ?? 0
            style.shadowDistance = track.style.shadow?.distance ?? 5
            style.background = track.style.background
            style.backgroundColor = MCPTools.hex(track.style.backgroundColor)
            style.backgroundOpacity = track.style.backgroundOpacity
            style.backgroundCornerRadius = track.style.backgroundCornerRadius
            let manifest = ZsirSubtitleOverlayManifest(projectID:projectID,width:p.width,height:p.height,
                frameRate:rate,style:style,cues:cues,durationMilliseconds:duration)
            let language = ["en","zh"].contains(track.language ?? "") ? track.language! : track.role.rawValue
            let label = "C\(lanes.count+1)_\(language)"
            lanes.append(Lane(label:label,track:track,manifest:manifest))
            groups.append(CaptionRenderer.layers(blocks,style:track.style,pinned:track.isPlaced))
        }
        guard !lanes.isEmpty else { throw MCPToolError(ui("没有可导出的字幕。","No captions to export.")) }
        self.package = Manifest(frames:frames,tracks:lanes,losses:losses)
        layers = groups
    }

    @MainActor static func requested(_ args:[String:Any],project:Project,model:EditorModel) throws -> Self {
        func ids(_ key:String) throws -> [UUID]? {
            guard let value = args[key] else { return nil }
            guard let raw = value as? [String] else { throw MCPToolError("invalid_"+key) }
            let parsed = raw.compactMap(UUID.init(uuidString:))
            guard Set(parsed).count == raw.count else { throw MCPToolError("invalid_"+key) }
            return parsed
        }
        return try Self(project,model:model,tracks:ids("caption_track_ids"),clips:Set(ids("clip_ids") ?? []))
    }

    func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys,.withoutEscapingSlashes,.prettyPrinted]
        return try encoder.encode(package)
    }

    var size:CGSize { CGSize(width:lanes[0].manifest.width,height:lanes[0].manifest.height) }
    func current(_ t:Double)->[(index:Int,layer:CaptionLayer)] {
        var active = [(Int,CaptionLayer)]()
        for (index,list) in layers.enumerated() {
            var a = 0,b = list.count
            while a < b {
                let i = (a+b)/2
                if list[i].end <= t { a = i+1 } else { b = i }
            }
            if list.indices.contains(a),list[a].start <= t { active.append((index,list[a])) }
        }
        return active
    }

    /// Reuse the established v1 ASS serializer for style and text escaping.
    func ass()->String {
        var head = [String](),styles = [String](),events = [String](),fields = ""
        for (i,lane) in lanes.enumerated() {
            var manifest = lane.manifest
            let base = manifest
            var style = base.style
            style.fontSize = max(1,Int((Double(style.fontSize)*min(size.width,size.height)/1080).rounded()))
            style.fontFamily = style.fontFamily.replacingOccurrences(of:",",with:" ").replacingOccurrences(of:"\n",with:" ")
            manifest = ZsirSubtitleOverlayManifest(projectID:base.projectID,width:base.width,height:base.height,
                frameRate:base.frameRate,style:style,cues:[],durationMilliseconds:base.durationMilliseconds)
            let lines = ZsirSubtitleExport.ass(manifest).components(separatedBy:"\n")
            if i == 0 {
                head = Array(lines.prefix(while:{ !$0.hasPrefix("Style:") }))
                fields = lines.first(where:{$0.hasPrefix("Format: Layer")}) ?? ""
            }
            if let definition = lines.first(where:{$0.hasPrefix("Style:")}) {
                styles.append(definition.replacingOccurrences(of:"Style: Default,",with:"Style: \(lane.label),"))
            }
            for cue in lane.manifest.cues {
                let start = ZsirSubtitleExport.assTime(cue.startMilliseconds)
                let end = ZsirSubtitleExport.assTime(cue.endMilliseconds)
                let t = Double(cue.startMilliseconds)/1000+0.00051
                let active = current(t)
                let positions = CaptionStack.compose(active.map(\.layer),output:size)
                let index = active.firstIndex(where:{$0.index == i})
                let box = index.flatMap { positions.indices.contains($0) ? positions[$0].glyph : nil }
                let x = Int((box?.midX ?? size.width*style.positionX).rounded())
                let y = Int((box?.midY ?? size.height*style.positionY).rounded())
                let text = ZsirSubtitleExport.assText(cue.text)
                events.append("Dialogue: \(i),\(start),\(end),\(lane.label),,0,0,0,,{\\an5\\pos(\(x),\(y))}\(text)")
            }
        }
        return (head+styles+["","[Events]",fields]+events).joined(separator:"\n")+"\n"
    }

    func render(to url:URL,progress:((Double)->Void)? = nil) async throws -> ZsirSubtitleRenderReport {
        let manifest = lanes[0].manifest, box = CGRect(origin:.zero,size:size)
        let context = CIContext(options:[.cacheIntermediates:false])
        let color = CGColorSpace(name:CGColorSpace.sRGB)!
        let clear = CIImage(color:.clear).cropped(to:box)
        let target = Double(package.frames)
        var counter = 0
        return try await ZsirSubtitleOverlayRenderer.render(manifest:manifest,to:url,exactFrames:package.frames) { t,buffer in
            var frame = clear
            for placed in CaptionStack.compose(current(t).map(\.layer),output:size) {
                frame = placed.image.composited(over:frame)
            }
            context.render(frame.cropped(to:box),to:buffer,bounds:box,colorSpace:color)
            counter += 1
            if counter % 12 == 0 || Double(counter) == target { progress?(Double(counter)/target) }
        }
    }

    /// Do not replace a sibling caption folder, even when a user has explicitly
    /// chosen to replace the video/XML itself.
    static func unusedFolder(beside destination:URL)->URL {
        let parent = destination.deletingLastPathComponent()
        let stem = destination.lastPathComponent + ".captions"
        var n = 1
        while true {
            let candidate = parent.appendingPathComponent(stem + (n == 1 ? "" : "-\(n)"),isDirectory:true)
            if !FileManager.default.fileExists(atPath:candidate.path) { return candidate }
            n += 1
        }
    }

    /// Stage and verify the entire package before moving into an unused directory.
    func write(folder:URL,movie:Bool,progress:((Double)->Void)? = nil) async throws {
        let files = FileManager.default
        guard !files.fileExists(atPath:folder.path) else { throw MCPToolError(ui("目标文件夹已存在，未覆盖。","Destination already exists. Nothing overwritten.")) }
        let temporary = folder.deletingLastPathComponent().appendingPathComponent(".captions-"+UUID().uuidString,isDirectory:true)
        try files.createDirectory(at:temporary,withIntermediateDirectories:false)
        defer { try? files.removeItem(at:temporary) }
        for lane in lanes {
            let data = Data(ZsirSubtitleExport.srt(lane.manifest.cues).utf8)
            try data.write(to:temporary.appendingPathComponent(lane.label+".srt"),options:.withoutOverwriting)
        }
        try Task.checkCancellation()
        try Data(ass().utf8).write(to:temporary.appendingPathComponent("captions.ass"))
        let address = temporary.appendingPathComponent("captions.json")
        try json().write(to:address)
        let read = try JSONDecoder().decode(Manifest.self,from:Data(contentsOf:address))
        guard read.tracks.map(\.manifest) == lanes.map(\.manifest) else { throw MCPToolError("manifest_readback_failed") }
        try package.losses.joined(separator:"\n").write(to:temporary.appendingPathComponent("README.txt"),atomically:true,encoding:.utf8)
        if movie { _ = try await render(to:temporary.appendingPathComponent("captions.mov"),progress:progress) }
        try Task.checkCancellation()
        try files.moveItem(at:temporary,to:folder)
    }
}
