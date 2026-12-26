import Foundation

/// Only inspect the scope bound on Send. A repair handle is valid for one
/// invocation, one stream selection and exactly one previously inspected gap.
extension AgentHarness {
    static var audioTools:[Object] {
        let ref = MCPTools.str("若消息有 @ 引用，传 get_context 返回的 @ref1 等标识。否则省略，沿用发送时范围。")
        return [
            MCPTools.tool("inspect_audio","检查音轨",
                "核对当前素材或成片实际可听的音轨、轨号、语言标签、声道及缺轨。仅返回已绑定的声音，不从中文标签猜测方言，不切换音轨。",
                ["mention":ref],readOnly:true),
            MCPTools.tool("inspect_coverage","检查漏字幕",
                "核对当前文稿版本和疑似漏字区间。时间单位为秒，按 clock 区分素材和成片。音量变化只是线索，不代表一定有讲话。只读，无上传。",
                ["mention":ref],readOnly:true),
            MCPTools.tool("propose_caption_repair","本机复核一处漏字幕",
                "用户希望补识别时，传本轮 inspect_coverage 返回的一处 gapID。回复结束后仅本机识别这一段，生成待审核差异，不自动应用，不上传。只看或检查时不调用。",
                ["gapID":MCPTools.str("当前回复的缺口标识")],required:["gapID"])
        ]
    }

    func inspectAudio(_ name:String, _ args:Object, on model:EditorModel) throws -> Object {
        let project = model.project
        var source:UUID?
        var bounds:Range<Double>?
        var owners:Set<UUID>?
        if let mention = args["mention"] as? String {
            guard let i = snapshot.references.indices.first(where:{ mention == "@ref\($0+1)" }) else { throw AgentReference.stale }
            let ref = snapshot.references[i]
            try ref.checked(in:project)
            if let clip = ref.clip {
                bounds = clip.start..<clip.end
                owners = ref.audioOwners(in:project)
            } else { source = ref.assetID }
        } else {
            guard args["mention"] == nil, snapshot.references.isEmpty else { throw AgentReference.stale }
            let scope = try snapshot.selection.get()
            source = scope.sourceID
            switch scope {
            case .range(let a,let b): bounds = a..<b
            case .words(let words): bounds = words.start..<words.end
            case .excerpts: throw MCPToolError(ui("请单独引用要检查的片段。","Mention a single clip to inspect."))
            default: break
            }
        }
        var data:Object = ["clock":source == nil ? "timeline":"source"]
        if name == "inspect_audio" {
            func entry(_ asset:MediaAsset, _ clip:Clip?) -> Object {
                let runtime = model.media.runtimes[asset.id]
                let chosen = clip == nil ? asset.audioStreamID : clip?.audioStreamID
                let tracks = runtime?.audioStreams ?? []
                let selected = chosen ?? tracks.first?.id
                var row:Object = ["name":asset.name, "missing":!tracks.contains { $0.id == selected },
                                  "streams":tracks.enumerated().map { i,t -> Object in
                    ["number":i+1,"id":t.id,"selected":t.id == selected,
                     "language":t.language ?? "und","channels":t.channels]
                }]
                if let clip { row["start"] = clip.start; row["end"] = clip.end }
                return row
            }
            if let asset = project.asset(source) { data["audio"] = [entry(asset,nil)] }
            else {
                guard source == nil else { throw AgentReference.stale }
                let clips = CaptionCoverage.audibleClips(in:project).filter { c in
                    (owners?.contains(c.id) ?? true) && (bounds?.overlaps(c.start..<c.end) ?? true)
                }
                data["count"] = clips.count
                data["audio"] = clips.prefix(100).compactMap { c in project.asset(c.assetID).map { entry($0,c) } }
            }
            return data
        }
        let report = model.captionCoverage(source:source)
        data["object"] = report.objectName
        data["version"] = report.versionLabel
        data["versionID"] = report.versionID
        let gaps = report.gaps.filter { gap in
            bounds.map { gap.range.lowerBound >= $0.lowerBound && gap.range.upperBound <= $0.upperBound } ?? true
        }
        data["count"] = gaps.count
        data["gaps"] = gaps.prefix(40).map { gap -> Object in
            let token = CutHash.text("\(id)|\(source?.uuidString ?? "timeline")|\(report.versionID)|\(gap.range)|\(gap.evidence.rawValue)")
            inspectedGaps[token] = (source,gap,report.versionID)
            return ["gapID":token,"start":gap.range.lowerBound,"end":gap.range.upperBound,"evidence":gap.evidence.rawValue]
        }
        return data
    }
}
