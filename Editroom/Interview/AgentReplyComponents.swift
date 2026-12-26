import Foundation

/// A model may request a *view*, never a command. Targets are short-lived aliases
/// from this turn's get_context. The browser only ever sees prose and opaque keys.
struct AgentReplyComponent: Identifiable {
    enum Layer:String, Codable, CaseIterable { case video, audio, captions }
    enum Body {
        case source(AgentReference,MediaStore.FileStamp?,Range<Double>,[Layer])
        case timeline(Range<Double>)
        case caption(UUID?,CaptionBlock,String)
    }
    let id = UUID()
    let stamp:CutStamp
    let session:UUID
    let body:Body

    @MainActor func available(in m:EditorModel) -> Bool {
        let now = m.cutStamp
        guard stamp.projectID == now.projectID, stamp.slot == now.slot, session == m.interview.viewIdentity else { return false }
        switch body {
        case .timeline(let range):
            // This is a live viewport, not a frozen copy of the old clips.
            return range.lowerBound < m.project.duration
        case .source(let ref,let file,_,_):
            guard let asset = m.project.asset(ref.assetID), !m.media.isOffline(asset),
                  file == nil || file == m.media.playbackStamps[asset.id] else { return false }
            do { try ref.checked(in:m.project); return true } catch { return false }
        case .caption(let source,let row,_):
            if let source { return m.inspectorRows(source).contains(row) }
            guard let track = row.trackID, let t = m.project.captionTrack(track), !t.locked,
                  !m.edits.subtitleLocks.contains(now.slot), let c = m.project.clip(row.clipID),
                  !m.project.isLocked(c.trackID) else { return false }
            return m.blocks(on:track).contains(row)
        }
    }

    @MainActor @discardableResult func accept(on m:EditorModel) -> Bool {
        guard case .caption(let source,let b,let text) = body, available(in:m),
              !m.cutInFlight, !m.cutRecoveryPending, !m.interview.busy else { return false }
        if let source {
            return m.updateSourceCaptions(source,rows:[b]) { $0.setCaptionText(b,to:text) }
        }
        guard let track = b.trackID else { return false }
        let rows = m.blocks(on:track), before = m.project
        m.mutate { p in
            p.materialize(rows,limit:b.clipID)
            p.setCaptionText(b,to:text)
            m.mirrorOriginalEdits([b],in:&p)
        }
        return m.project != before
    }
}

struct AgentReplyPart:Encodable {
    let text:String?
    let slot:UUID?
    let component:AgentReplyComponent?
    private enum CodingKeys:String,CodingKey { case text,slot }
    init(_ text:String) { self.text = text;slot = nil;component = nil }
    init(_ card:AgentReplyComponent) { text = nil;slot = card.id;component = card }
}

@MainActor
struct AgentReplyCatalog {
    typealias Layer = AgentReplyComponent.Layer
    static let fence = "~~~tancut"
    static let instructions = """
    Display-only native views are available when get_context contains views. When requested, embed up to four
    views between short Markdown paragraphs. A view is one JSON object fenced on its own lines exactly like this:
    ~~~tancut
    {"kind":"timeline","startMs":0,"endMs":3000}
    ~~~
    Other shapes: {"kind":"source","ref":"s1","startMs":0,"endMs":5000,"layers":["video","audio","captions"]}
    or {"kind":"caption","ref":"c1","after":"corrected single subtitle"}.
    Use ONLY aliases, layers and ranges from this turn's views. Times are integer milliseconds, end exclusive.
    timeline uses the active timeline clock, source uses the original file clock. For a requested range show that
    precise range. For a source with no requested range show the entire source. Include every available source
    layer unless the user asks for a subset. Propose caption spelling only for a real cue and only on request.
    Do not print aliases or JSON outside the fence. No extra fields, URLs, code, commands, claims of edits or invented
    references. If a referenced object is missing ask for it briefly. Displaying a view never edits the project.
    """

    static func requested(_ prompt:String) -> Bool {
        let q = prompt.lowercased()
        let subject = ["时间线区间","时间线片段","时间线范围","播放头附近","时间线卡片","区间卡片","素材块","素材卡片","视频块","音频块","字幕块","字幕校对","校对卡","校对建议","片段卡片","timeline range","timeline card","source card","media card","caption card","caption suggestion","subtitle correction"]
        // "Insert this timeline clip" is still an edit, even when its noun is also a card name.
        let edit = ["找出","筛选","选出","剪出","插入","追加","删除","加入时间线","append","insert","delete","pick out"]
        if edit.contains(where:q.contains) && !["展示","卡片","预览","show ","card","preview"].contains(where:q.contains) { return false }
        if subject.contains(where:q.contains) { return true }
        let show = ["给我看","让我看","展示","显示","预览","卡片","展开","show me","preview","show "]
        return show.contains(where:q.contains) &&
            ["时间线","播放头","素材","@ref","timeline","playhead","区间","字幕校对"].contains(where:q.contains) &&
            !["找出","筛选","选出","剪出","插入","追加","append","insert","pick out"].contains(where:q.contains)
    }

    private struct Source {
        let reference:AgentReference
        let file:MediaStore.FileStamp?
        let duration:Double
        let layers:[Layer]
        let fps:Double
    }
    private let context:AgentTurnContext
    private let session:UUID
    private var sources:[String:Source] = [:]
    private var captions:[String:(UUID?,CaptionBlock)] = [:]
    private(set) var data:[String:Any] = [:]

    init(on m:EditorModel, context:AgentTurnContext, prompt:String) {
        self.context = context
        self.session = m.interview.viewIdentity
        let p = m.project
        var assets:[MediaAsset] = []
        var seen = Set<UUID>()
        func include(_ a:MediaAsset?) {
            guard let a, a.kind != .image, a.duration.isFinite, a.duration > 0, a.duration < 1e9,
                  seen.insert(a.id).inserted else { return }
            assets.append(a)
        }
        let q = prompt.lowercased()
        // Never disclose the rest of the library just because a single file was mentioned.
        for r in context.references where r.clip == nil { include(p.asset(r.assetID)) }
        if context.references.isEmpty {
            if let id = m.documentSourceID { include(p.asset(id)) }
            for a in p.assets where !a.name.isEmpty && q.contains(a.name.lowercased()) { include(a) }
        }
        var choices:[[String:Any]] = [], cues:[[String:Any]] = []
        for a in assets.prefix(20) {
            let key = "s\(choices.count+1)"
            var layers:[Layer] = []
            if a.kind == .video { layers.append(.video) }
            if a.hasAudio || a.kind == .audio { layers.append(.audio) }
            if p.sourceCaptions?[a.id] != nil || m.contentTranscript(a)?.isEmpty == false ||
                p.clips.contains(where:{ $0.assetID == a.id && $0.captionTake != nil }) { layers.append(.captions) }
            sources[key] = Source(reference:AgentReference(a),file:m.media.playbackStamps[a.id],
                                  duration:a.duration,layers:layers,fps:a.fps > 1 ? a.fps : 30)
            choices.append(["ref":key,"name":String(a.name.prefix(120)),"durationMs":Int((a.duration*1000).rounded()),
                            "layers":layers.map(\.rawValue)])
        }
        // Only send nearby cue text for an explicit review, never on a normal timecode question.
        if ["字幕","校对","错字","错别字","纠错","caption","subtitle","proofread"].contains(where:q.contains) {
            let source:UUID? = ["时间线","timeline"].contains(where:q.contains) ? nil : assets.first?.id
            let rows = m.inspectorRows(source)
            let focus = source == nil ? context.playhead :
                (m.browser.target?.id == source ? m.browser.range.time : 0)
            let selected = source == nil ? m.captionSelection : m.sourceCaptionSelection
            let ordered = rows.sorted {
                let a = selected.contains($0.id) ? -1 : max(0,$0.start-focus,focus-$0.end)
                let b = selected.contains($1.id) ? -1 : max(0,$1.start-focus,focus-$1.end)
                return a == b ? $0.start < $1.start : a < b
            }
            for row in ordered.prefix(12) where row.text.count <= 240 {
                let key = "c\(cues.count+1)"
                captions[key] = (source,row)
                cues.append(["ref":key,"text":row.text,"startMs":Int((row.start*1000).rounded()),
                             "domain":source == nil ? "timeline" : "s1"])
            }
        }
        data = ["sources":choices,"cues":cues,"timelineEndMs":Int((context.duration*1000).rounded())]
    }

    private struct Spec:Decodable {
        let kind:String
        let ref:String?
        let startMs:Int?
        let endMs:Int?
        let layers:[Layer]?
        let after:String?
    }

    private func bind(_ json:String) -> AgentReplyComponent? {
        let bytes = Data(json.utf8)
        guard bytes.count <= 2048, let obj = try? JSONSerialization.jsonObject(with:bytes) as? [String:Any],
              let spec = try? JSONDecoder().decode(Spec.self,from:bytes) else { return nil }
        let keys = Set(obj.keys)
        func range(_ duration:Double, _ fps:Double) -> Range<Double>? {
            guard let a = spec.startMs, let b = spec.endMs, a >= 0, b > a, duration.isFinite, fps.isFinite, fps > 0,
                  Double(b) <= (duration*1000).rounded() else { return nil }
            let lo = Double(a)/1000, hi = Double(b) == (duration*1000).rounded() ? duration : Double(b)/1000
            guard hi-lo >= 1/fps-0.001 else { return nil }
            return lo..<hi
        }
        let body:AgentReplyComponent.Body
        switch spec.kind {
        case "timeline":
            guard keys == ["kind","startMs","endMs"], let interval = range(context.duration,context.fps) else { return nil }
            body = .timeline(interval)
        case "source":
            guard keys == ["kind","startMs","endMs","ref","layers"], let key = spec.ref, let s = sources[key],
                  let interval = range(s.duration,s.fps), let layers = spec.layers, !layers.isEmpty,
                  Set(layers).isSubset(of:s.layers), Set(layers).count == layers.count else { return nil }
            body = .source(s.reference,s.file,interval,s.layers.filter(layers.contains))
        case "caption":
            guard keys == ["kind","ref","after"], let ref = spec.ref, let (source,row) = captions[ref],
                  let text = spec.after?.trimmingCharacters(in:.whitespacesAndNewlines),
                  !text.isEmpty, text != row.text, text.count <= 240, text.rangeOfCharacter(from:.controlCharacters) == nil
            else { return nil }
            body = .caption(source,row,text)
        default:return nil
        }
        return AgentReplyComponent(stamp:context.stamp,session:session,body:body)
    }

    func parse(_ text:String) -> [AgentReplyPart] {
        var prose = [String](), code = [String](), parts = [AgentReplyPart]()
        var close:String?, count = 0
        let fallback = ui("这张卡片的范围或来源无效，请重新指定。","Invalid source or range. Specify it again.")
        func flush() {
            let value = prose.joined(separator:"\n").trimmingCharacters(in:.whitespacesAndNewlines)
            if !value.isEmpty { parts.append(AgentReplyPart(value)) }
            prose = []
        }
        for line in text.components(separatedBy:"\n") {
            let clean = line.trimmingCharacters(in:.whitespacesAndNewlines)
            if let delimiter = close {
                if clean == delimiter {
                    if count < 4, let card = bind(code.joined(separator:"\n")) {
                        parts.append(AgentReplyPart(card)); count += 1
                    } else if count < 4 { parts.append(AgentReplyPart(fallback)) }
                    code = []; close = nil
                } else { code.append(line) }
            } else if clean == Self.fence || clean == "```tancut"
                || clean == "~~~" + TanCut.legacyDisplayName.lowercased()
                || clean == String(repeating:"`",count:3) + TanCut.legacyDisplayName.lowercased() {
                flush();close = String(clean.prefix(3))
            } else { prose.append(line) }
        }
        if close != nil { prose.append(fallback) }
        flush()
        return parts
    }
}
