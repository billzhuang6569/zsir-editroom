import Foundation

/// An @ token is bound at pick time. Neither the displayed name nor the
/// ordinary editor selection is ever used to look up the object on send.
struct AgentReference: Identifiable, Equatable {
    enum Key: Codable, Hashable { case clip(UUID), asset(UUID) }
    let id: Key
    let assetID: UUID
    let name: String
    let track: String?
    let clip: Clip?
    let duration: Double
    let kind: MediaKind
    let token: String
    private let width:Int
    private let height:Int
    private let fps:Double
    private let sourceURL:URL
    private let sourceStream:Int32?

    init(_ asset: MediaAsset, clip: Clip? = nil, track: String? = nil, suffix: String = "") {
        self.assetID = asset.id
        sourceURL = asset.url
        sourceStream = asset.audioStreamID
        width = asset.width
        height = asset.height
        fps = asset.fps
        self.id = clip.map { .clip($0.id) } ?? .asset(asset.id)
        self.name = asset.name
        self.track = track
        self.clip = clip
        self.duration = clip?.duration ?? asset.duration
        self.kind = clip?.kind == .audio ? .audio : asset.kind
        let clean = asset.name.replacingOccurrences(of:#"[\r\n\t@【】]+"#,with:" ",options:.regularExpression)
        let short = clean.count <= 28 ? clean : String(clean.prefix(16)) + "…" + String(clean.suffix(9))
        let label = track.map { $0 + " · " } ?? ""
        self.token = "@【" + label + short + suffix + "】"
    }

    var previewAudioStreamID: Int32? {
        guard let clip else { return sourceStream }
        return clip.audioStreamID
    }

    func previewTime(_ fraction:Double) -> Double {
        let t = max(0,min(0.999,fraction))
        guard let clip else { return duration * t }
        if clip.isFreeze { return clip.sourceStart }
        return clip.sourceTime(at:clip.start + clip.duration * (clip.playsBackwards ? 1-t : t))
    }

    func checked(in project:Project) throws {
        guard let a = project.asset(assetID), a.name == name, a.url == sourceURL, a.width == width,
              a.height == height, a.fps == fps, clip != nil || a.audioStreamID == sourceStream else { throw Self.stale }
        if let clip {
            let tracks = clip.kind == .video ? project.videoTracks : project.audioTracks
            guard project.clip(clip.id) == clip, let index = tracks.firstIndex(where:{ $0.id == clip.trackID }),
                  track == (clip.kind == .video ? "V":"A") + String(index+1) else { throw Self.stale }
        } else if duration != a.duration || kind != a.kind { throw Self.stale }
    }
    /// Empty means that an unlinked camera is timed against the audible mix.
    func audioOwners(in project:Project) -> Set<UUID> {
        guard let clip else { return [] }
        if clip.kind == .audio { return [clip.id] }
        guard let link = clip.linkID else { return [] }
        let audible = Set(project.audioTracks.filter(project.isAudible).map(\.id))
        return Set(project.clips.filter { $0.kind == .audio && $0.linkID == link && audible.contains($0.trackID) }.map(\.id))
    }

    func contains(_ c:SpeechCandidate,in doc:InterviewEvidence) -> Bool {
        guard let clip else { return doc.scope.sourceID == assetID }
        guard doc.scope.sourceID == nil, c.start >= clip.start-0.000001, c.end <= clip.end+0.000001 else { return false }
        let owners = audioOwners(in:doc.project)
        if owners.isEmpty { return true }
        return owners.contains(where:{ "occ_"+$0.uuidString == c.occurrence })
    }

    static var stale:MCPToolError {
        MCPToolError(ui("引用的片段有变化，请重新 @ 选择。","A referenced clip changed. Pick it again with @."))
    }

    func data(fps:Double) -> [String:Any] {
        var out:[String:Any] = ["domain":clip == nil ? "media" : "timeline","assetID":assetID.uuidString,
                               "name":name,"kind":kind.rawValue,"durationMs":Int((duration*1000).rounded())]
        if kind != .audio {
            out["width"] = width
            out["height"] = height
            if self.fps.isFinite && self.fps > 0 { out["sourceFPS"] = self.fps }
        }
        if let c = clip {
            out["clipID"] = c.id.uuidString
            out["track"] = track
            out["trackID"] = c.trackID.uuidString
            out["startFrame"] = Int((c.start*fps).rounded())
            out["endFrameExclusive"] = Int((c.end*fps).rounded())
            out["startTimecode"] = Timecode.full(c.start,fps:fps)
            out["endTimecodeExclusive"] = Timecode.full(c.end,fps:fps)
            out["sourceInMs"] = Int((c.sourceStart*1000).rounded())
            out["sourceOutMs"] = Int(((c.sourceStart+c.sourceLength)*1000).rounded())
            out["reversed"] = c.isReversed
        }
        return out
    }
}

struct AgentReferenceCatalog {
    enum Group:Hashable { case timeline, all, event(UUID), unassigned }
    struct Section:Identifiable {
        var id:Group
        var name:String
        var items:[AgentReference]
    }
    let sections:[Section]

    init(_ project:Project, events:[LibraryBook.Event],reserving:[String:AgentReference] = [:]) {
        var used = Set<String>()
        func entry(_ a:MediaAsset, _ c:Clip? = nil, _ track:String? = nil) -> AgentReference {
            let suffix = c.map { " · " + Timecode.full($0.start,fps:project.fps) } ?? ""
            var index = 1
            var item = AgentReference(a,clip:c,track:track,suffix:suffix)
            while used.contains(item.token) || (reserving[item.token].map { $0 != item } ?? false) {
                index += 1
                item = AgentReference(a,clip:c,track:track,suffix:suffix+" #\(index)")
            }
            used.insert(item.token)
            return item
        }
        let byID = Dictionary(project.assets.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
        let groups = Dictionary(grouping:project.clips.filter { $0.kind.usesSource },by:\.trackID)
        var clips:[AgentReference] = []
        for tracks in [project.videoTracks,project.audioTracks] {
            for (i,track) in tracks.enumerated() {
                let label = (track.kind == .video ? "V":"A") + String(i+1)
                let ordered = (groups[track.id] ?? []).sorted { $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start < $1.start }
                for c in ordered {
                    guard let asset = c.assetID.flatMap({ byID[$0] }) else { continue }
                    clips.append(entry(asset,c,label))
                }
            }
        }
        let pool = project.assets.map { entry($0) }
        var list = [Section(id:.timeline,name:ui("时间线","Timeline"),items:clips),
                    Section(id:.all,name:ui("全部素材","All media"),items:pool)]
        var assigned = Set<UUID>()
        for e in events {
            assigned.formUnion(e.members)
            list.append(Section(id:.event(e.id),name:e.name,items:pool.filter { e.members.contains($0.assetID) }))
        }
        if !events.isEmpty {
            let rest = pool.filter { !assigned.contains($0.assetID) }
            if !rest.isEmpty { list.append(Section(id:.unassigned,name:ui("未分类","Unassigned"),items:rest)) }
        }
        sections = list
    }

    func matches(_ group:Group, _ query:String) -> [AgentReference] {
        let rows = sections.first { $0.id == group }?.items ?? []
        let q = query.trimmingCharacters(in:.whitespacesAndNewlines)
        return q.isEmpty ? rows : rows.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.token.localizedCaseInsensitiveContains(q) }
    }
}

/// Snapshot on Return, before dispatching any async work. Model.playhead is
/// always the edit cursor, including while the source viewer is skimming.
struct AgentTurnContext {
    let stamp:CutStamp
    let selection:Result<InterviewScope,Error>
    let nativeSelection:Result<InterviewScope,Error>
    let selectedSourceIDs:[UUID]
    let selectedClipIDs:Set<UUID>
    let timeline:String
    let fps:Double
    let duration:Double
    let playhead:Double
    let references:[AgentReference]
    var timecode:String { Timecode.full(playhead,fps:fps) }
    var frame:Int { Int((playhead*fps).rounded()) }
    @MainActor init(_ editor:EditorModel, references:[AgentReference] = []) {
        stamp = editor.cutStamp
        nativeSelection = Result { try InterviewScope.current(editor) }
        selectedSourceIDs = editor.project.assets.filter { editor.mediaSelection.contains($0.id) }.map(\.id)
        selectedClipIDs = editor.selection
        selection = Result { try editor.interview.scope(on:editor) }
        timeline = editor.timelineTitle
        fps = editor.project.fps
        duration = editor.project.duration
        playhead = editor.playhead
        self.references = references
    }

    var context:[String:Any] {
        ["timelineSlot":stamp.slot,"timelineTitle":timeline,"revision":stamp.revision,
         "playheadFrame":frame,"playheadMs":Int((playhead*1000).rounded()),"playheadTimecode":timecode,
         "timelineDurationMs":Int((duration*1000).rounded()),"timelineFPS":fps,
         "references":references.enumerated().map { i,r in
             var data = r.data(fps:fps)
             data["mention"] = "@ref\(i+1)"
             return data
         }]
    }

    static func bound(_ value:String,in available:[String:AgentReference]) throws -> [AgentReference] {
        var rest = value[...], rows:[AgentReference] = []
        while let at = rest.range(of:"@【") {
            guard let end = rest[at.upperBound...].firstIndex(of:"】"),
                  let ref = available[String(rest[at.lowerBound...end])] else { throw AgentReference.stale }
            if !rows.contains(where:{ $0.id == ref.id }) { rows.append(ref) }
            rest = rest[rest.index(after:end)...]
        }
        guard rows.count <= 20 else { throw MCPToolError(ui("一次最多引用 20 个片段。","Mention up to 20 clips at once.")) }
        return rows
    }

    /// File names are untrusted data. They cannot trigger a host command or
    /// become a numeric constraint when the local intent parser reads a prompt.
    func instruction(_ prompt:String) -> String {
        var value = prompt
        for (i,r) in references.enumerated() { value = value.replacingOccurrences(of:r.token,with:"@ref\(i+1)") }
        return value
    }
}

extension AgentTurnContext {
    /// A clip is a range of the edit, never a name search over the raw movie.
    /// For an audio mention, only words owned by that occurrence are eligible.
    /// Linked video uses its audible partner. Other video uses the program mix.
    @MainActor func scopes(on m:EditorModel) throws -> [InterviewScope] {
        guard !references.isEmpty else { return [] }
        let project = m.project
        for r in references { try r.checked(in:project) }
        let clips = references.filter { $0.clip != nil }
        var result = references.filter { $0.clip == nil }.map { InterviewScope.asset($0.assetID) }
        if !clips.isEmpty {
            let doc = m.contentDocument(nil)
            var included = IndexSet()
            for ref in clips {
                guard let c = ref.clip else { throw AgentReference.stale }
                let owners = Set(ref.audioOwners(in:project).map(\.uuidString))
                var found = false
                for (i,w) in doc.words.enumerated() where w.start >= c.start-0.000001 && w.end <= c.end+0.000001 {
                    if !owners.isEmpty && !owners.contains(String(w.owner.prefix(while:{ $0 != "/" }))) { continue }
                    included.insert(i)
                    found = true
                }
                guard found else { throw Self.missingTranscript }
            }
            let picks = included.rangeView.map { ContentSelection(doc,$0) }
            guard !picks.isEmpty, picks.count <= 100 else { throw Self.missingTranscript }
            result.insert(.excerpts(picks),at:0)
        }
        return result
    }
    static var missingTranscript:MCPToolError {
        MCPToolError(ui("引用范围里没有完整、可用的原话。请检查所选音轨，或先识别字幕。",
                        "No complete speech in a referenced range. Check the audio track or transcribe it first."))
    }
}

/// Multiple source documents can have a c1. Prefix only the mixed-source
/// view, so single-document drafts and external MCP retain their exact IDs.
struct AgentSources {
    let primary:InterviewEvidence
    let additional:[InterviewEvidence]
    init(_ primary:InterviewEvidence, others:[InterviewEvidence] = []) {
        self.primary = primary
        additional = others
    }
    var all:[InterviewEvidence] { [primary]+additional }
    var isMixed:Bool { !additional.isEmpty }
    var resultIDs:[String] { all.map(\.resultSet) }
    var count:Int { all.reduce(0) { $0+$1.candidates.count } }
    var wordCount:Int { all.reduce(0) { $0 + $1.passages.reduce(0) { $0 + $1.count } } }
    func document(_ c:SpeechCandidate) -> InterviewEvidence {
        guard isMixed, let key = c.id.split(separator:".").first, let i = Int(key.dropFirst()), i > 0, i <= all.count else { return primary }
        return all[i-1]
    }
    func hits(_ query:String) -> [SpeechCandidate] {
        if !isMixed { return primary.hits(query) }
        return all.enumerated().flatMap { number,e in e.hits(query).map { alias($0,number) } }
    }
    func alias(_ c:SpeechCandidate,_ index:Int) -> SpeechCandidate {
        guard isMixed else { return c }
        return .init(id:"r\(index+1)."+c.id,occurrence:c.occurrence,words:c.words,text:c.text,start:c.start,end:c.end,reason:c.reason)
    }
    func candidate(_ id:String) throws -> SpeechCandidate { try candidate(id,reason:nil) }

    func candidate(_ id:String, reason:String?) throws -> SpeechCandidate {
        guard isMixed else { return try primary.candidate(id,reason:reason) }
        let parts = id.split(separator:".",maxSplits:1)
        guard parts.count == 2, let index = Int(parts[0].dropFirst()), index > 0, index <= all.count else { throw AgentBoard.stale }
        let c = try alias(all[index-1].candidate(String(parts[1]),reason:reason),index-1)
        guard c.id == id else { throw AgentBoard.stale }
        return c
    }

    func exactQuote(first:String,last:String,reason:String? = nil) throws -> SpeechCandidate {
        let documents = all.enumerated().filter { _,document in document.positions[first] != nil }
        guard documents.count == 1, let (index,document) = documents.first else {
            throw MCPToolError("首词必须来自本轮结果集中的唯一转写位置。")
        }
        return try alias(document.exactQuote(first:first,last:last,reason:reason),index)
    }

    @MainActor func validate(on m:EditorModel) throws {
        try m.validateCutStamp(primary.stamp)
        for e in all {
            guard m.project == e.project, try m.interviewEvidence(scope:e.scope).resultSet == e.resultSet else { throw AgentBoard.stale }
        }
    }
    func checkFiles(_ clips:[Clip]) throws {
        var remaining = Set(clips.compactMap(\.assetID))
        for e in all {
            let subset = clips.filter { c in c.assetID.map { e.files[$0] != nil } == true }
            try e.checkFiles(subset)
            remaining.subtract(subset.compactMap(\.assetID))
        }
        guard remaining.isEmpty else { throw AgentBoard.stale }
    }
}

extension AgentTurnContext {
    func isMetadataQuestion(_ prompt:String) -> Bool {
        let lower = prompt.lowercased()
        let edit = ["剪出","剪成","插入","追加","放到","删掉","提取","筛选","金句","原话","谈到","说了","search","pick ","quote","cut ","insert","append"]
        if edit.contains(where:lower.contains) { return false }
        return ["播放头","光标","时间码","几分几秒","playhead","cursor","timecode","刚才说","上一条消息","记住","还记得","remember","previous message"].contains(where:lower.contains) ||
            (!references.isEmpty && ["时长","多长","哪条轨","位置","文件名","素材名","分辨率","起点","到哪","开始时间","从哪","什么时候","duration","length","track","where","start time","name"].contains(where:lower.contains))
    }
}
