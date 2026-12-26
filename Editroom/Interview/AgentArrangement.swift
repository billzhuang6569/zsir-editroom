import Foundation

/// Frame-validated placement. The composer supplies a structured tool argument.
struct AgentArrangement {
    let at:Double?
    let breaths:Bool

    init(at:Double?,breaths:Bool) { self.at = at; self.breaths = breaths }

    init?(_ prompt:String, playhead:Double, fps:Double = 30) {
        let s = prompt.lowercased().replacingOccurrences(of:"：",with:":")
        func has(_ expressions:[String]) -> Bool { expressions.contains(where:s.contains) }
        guard !has(["不要","先别","不想","不动","别把","取消","如果","假如","能否","吗","？","?","解释","只问","只找","找出","挑选","筛选","删除","删掉","只留","换成","don't","do not","what if","remove","find "]) else { return nil }
        let gap = has(["气口","呼吸","停顿","breath","pauses"])
        let place = has(["插入","插到","放在","放到","移至","移到","放进","加入","挪到","接在","insert","place ","move ","put "])
        guard place || gap else { return nil }
        var position:Double?
        if place {
            if has(["播放头","光标","当前位置","这里","playhead","cursor","right here"]) {
                position = playhead
            } else {
                let number = #"([0-9]{1,5}|[一二两三四五六七八九十]+)"#
                let time = #"(?<![\d:])(\d{1,3}):([0-5]\d)(?::([0-5]\d))?(?![:\d])"#
                let units = #"(?:从|在|到|至|第|at\s*|to\s*)\s*(?:第\s*)?"# + number + #"\s*(分钟|分|秒|minutes?|seconds?|s\b)(?:\s*(\d{1,2})\s*秒)?"#
                func first(_ pattern:String) -> [String]? {
                    guard let expr = try? NSRegularExpression(pattern:pattern),
                          let match = expr.firstMatch(in:s,range:NSRange(s.startIndex...,in:s)) else { return nil }
                    return (0..<match.numberOfRanges).map { index in
                        Range(match.range(at:index),in:s).map { String(s[$0]) } ?? ""
                    }
                }
                if let v = first(#"(?<![\d:])\d{1,3}:[0-5]\d:[0-5]\d:(\d{2,3})(?![:\d])"#) {
                    guard let frames = Int(v[1]), frames < Int(fps.rounded()) else { return nil }
                    position = Timecode.parse(v[0],fps:fps)
                } else if let v = first(time), let a = Int(v[1]), let b = Int(v[2]) {
                    position = Double(Int(v[3]).map { a*3600+b*60+$0 } ?? (a*60+b))
                } else if let v = first(units), let a = Int(v[1]) ?? InterviewIntent.index(v[1].replacingOccurrences(of:"两",with:"二")).map({ $0+1 }) {
                    let minutes = v[2].hasPrefix("分") || v[2].hasPrefix("min")
                    position = Double(minutes ? a*60+(Int(v[3]) ?? 0) : a)
                }
            }
            guard position != nil else { return nil }
        }
        self.at = position
        breaths = gap
    }

    static func count(_ prompt:String) -> Int? {
        // "各选一句" limits each source, not the entire selection.
        if prompt.range(of:#"(?:各|每个|每段|每条|每份|每一|分别|各自|each\b|per (?:source|clip)\b)"#,
                        options:[.regularExpression,.caseInsensitive]) != nil { return nil }
        guard let regex = try? NSRegularExpression(pattern:#"(?:找|挑|选|给|留|列|pick |choose |find |keep )[^，。！？\d]{0,6}([1-9]\d?|[一二两三四五六七八九十]+)\s*(?:句|局|条|段|个|clips?|quotes?)"#,options:.caseInsensitive),
              let m = regex.firstMatch(in:prompt,range:NSRange(prompt.startIndex...,in:prompt)),
              let r = Range(m.range(at:1),in:prompt) else { return nil }
        let number = String(prompt[r]).replacingOccurrences(of:"两",with:"二")
        return Int(number) ?? InterviewIntent.index(number).map { $0+1 }
    }
}

/// Attached to the same journal round as the timeline edit. Older documents
/// decode without these fields. The baseline is a packed edit, without media.
struct StoredAgentPlacement: Codable, Equatable {
    struct Row: Codable, Equatable {
        let id: UUID
        let candidateID: String
        let anchor: String
        let lastAnchor: String
        let reason: String?
        let frames: [Range<Int>]
        let instances: [UUID]
    }

    let groupID: UUID
    let priorID: String?
    let start: Double
    let length: Double
    let ripple: Bool
    let baseline: Data
    let scopes: [InterviewScope]
    let files: [UUID:MediaStore.FileStamp]
    let rows: [Row]
    let references: [AgentReference.Key]?
    let recoverable: Bool?
    let manuallyEditedRows: Set<UUID>?
    let sourceHash: String
    var order: [UUID] { rows.map(\.id) }

    init(source:AgentBoard,order:[UUID],baseline:Project,edit:ContentEdit,partCounts:[Int],prior:AgentPlacementRecord?,manuallyEditedRows:Set<UUID> = []) throws {
        groupID = source.id
        priorID = prior?.id
        start = edit.start
        length = edit.duration
        ripple = edit.ripple
        self.baseline = try prior?.stored.baseline ?? CutRound.pack(baseline)
        scopes = source.sources.all.map(\.scope)
        references = source.references.map(\.id)
        recoverable = source.draftKey == nil && Set(source.order) == Set(order)
        self.manuallyEditedRows = manuallyEditedRows
        guard partCounts.count == order.count, partCounts.allSatisfy({ $0 > 0 }),
              partCounts.reduce(0,+) == edit.partClipIDs.count else { throw AgentBoard.stale }
        files = source.sources.all.reduce(into:[:]) { $0.merge($1.files,uniquingKeysWith:{ first,_ in first }) }
        sourceHash = CutHash.text(source.sources.all.map(\.transcriptRevision).joined(separator:"|"))
        var offset = 0
        rows = try zip(source.selection(order),partCounts).map { row,count in
            let c = row.candidate
            let doc = source.sources.document(c)
            let end = offset + count
            let instances = edit.partClipIDs[offset..<end].flatMap { $0 }
            offset = end
            return Row(id:row.id,candidateID:c.id,anchor:doc.ids[c.words.lowerBound],lastAnchor:doc.ids[c.words.upperBound-1],
                       reason:row.reason,frames:row.frames,instances:instances)
        }
        guard rows.count == order.count, offset == edit.partClipIDs.count else { throw AgentBoard.stale }
    }
}

struct AgentPlacementRecord {
    let id: String
    let stored: StoredAgentPlacement
    let source: AgentBoard
    let baseline: Project
    let after: Project
    var start: Double { stored.start }
    var order: [UUID] { stored.order }

    /// Follow exact IDs first. A split half may be recovered only when its
    /// source and timeline interval fit exactly one still-identifiable clip.
    func liveRows(in current:Project) throws -> [UUID:[Clip]] {
        let status = rowStatus(in:current)
        return try Dictionary(uniqueKeysWithValues:stored.rows.map { row in
            guard let result = status[row.id] else { throw AgentBoard.stale }
            return (row.id,try result.get())
        })
    }

    func rowStatus(in current:Project) -> [UUID:Result<[Clip],Error>] {
        let originals = Set(stored.rows.flatMap(\.instances))
        let stable = after.clips.filter { originals.contains($0.id) && current.clip($0.id) != nil }
        let unrelated = Set(after.clips.map(\.id)).subtracting(originals)
        var children: [UUID:[Clip]] = [:]
        for clip in current.clips where !originals.contains(clip.id) && !unrelated.contains(clip.id) {
            let matches = stable.filter { original in
                guard clip.playsSource, original.playsSource, clip.assetID == original.assetID,
                      clip.trackID == original.trackID, clip.kind == original.kind,
                      clip.start >= original.start - 1e-6, clip.end <= original.end + 1e-6,
                      abs(clip.sourceStart - original.sourceTime(at:clip.start)) < 1e-6,
                      abs(clip.sourceTime(at:clip.end) - original.sourceTime(at:clip.end)) < 1e-6,
                      let left = current.clip(original.id), left.end <= clip.start + 1e-6 else { return false }
                return true
            }
            if matches.count == 1, let owner = matches.first?.id {
                children[owner,default:[]].append(clip)
            }
        }
        return Dictionary(uniqueKeysWithValues:stored.rows.enumerated().map { index,row in
            (row.id, Result {
                try row.instances.flatMap { id -> [Clip] in
                    guard let clip = current.clip(id), let original = after.clip(id),
                          clip.kind == original.kind, clip.assetID == original.assetID,
                          clip.trackID == original.trackID, clip.start >= original.start - 1e-6,
                          clip.end <= original.end + 1e-6 else {
                        throw MCPToolError(ui("第 \(index+1) 段有片段缺失或移动，请在时间线核对。","Row \(index+1) has a missing or moved clip. Check it on the timeline."))
                    }
                    return [clip] + (children[id] ?? [])
                }
            })
        })
    }

    func removing(from current:Project,rows:[UUID:[Clip]]) throws -> Project {
        func without(_ project:Project,ids:Set<UUID>) -> Project {
            var result = project
            result.clips.removeAll { ids.contains($0.id) }
            result.captionSplits?.removeAll { ids.contains($0.clipID) }
            if result.captionSplits?.isEmpty == true { result.captionSplits = nil }
            return result
        }
        let ids = Set(rows.values.flatMap { $0.map(\.id) })
        let originalIDs = Set(stored.rows.flatMap(\.instances))
        guard without(current,ids:ids) == without(after,ids:originalIDs) else {
            throw MCPToolError(ui("已放置组以外还有手工修改，请在时间线核对移动范围。","There are other manual timeline edits. Review the move range on the timeline."))
        }
        return baseline
    }

    func editedRows(_ rows:[UUID:[Clip]]) -> Set<UUID> {
        let changed = stored.rows.filter { row in
            row.instances.compactMap(after.clip) != rows[row.id]
        }
        return (stored.manuallyEditedRows ?? []).union(changed.map(\.id))
    }

    func parts(_ ids:[UUID],from current:Project,rows:[UUID:[Clip]]) throws -> [ContentEdit.Part] {
        let time = CutTime(current.fps)
        return try ids.map { id in
            guard let clips = rows[id], let a = clips.map(\.start).min(), let b = clips.map(\.end).max() else { throw AgentBoard.stale }
            var project = current
            project.clips = clips
            let rowIDs = Set(clips.map(\.id))
            project.captionSplits = current.captionSplits?.filter { rowIDs.contains($0.clipID) }
            let selection = ContentSelection(assetID:nil,start:a,end:b)
            return ContentEdit.Part(selection:selection,source:project,frames:time.frame(a,.toNearestOrAwayFromZero)..<time.frame(b,.toNearestOrAwayFromZero),
                                    preserveClipIDs:true)
        }
    }
}

struct PendingArrangement {
    let id = UUID()
    let original:AgentBoard
    let prepared:AgentBoard
    let prior:AgentPlacementRecord?
    let stamp:CutStamp
    let edit:ContentEdit
    let baseline:Project
    let partCounts:[Int]
    let current:Project
    let compiled:Project
    let manuallyEditedRows:Set<UUID>
    let breathNote:String
    var at:Double { edit.start }
    var moving:Bool { prior != nil }
    var time:String {
        if abs(at.rounded()-at) > 0.001 { return Timecode.string(at,fps:prepared.evidence.project.fps) }
        let full = InterviewEvidence.clock(at)
        return at >= 3600 ? full : String(full.suffix(5))
    }
    var title:String { moving ? ui("移到 \(time)","Move to \(time)") : ui("插入 \(time)","Insert at \(time)") }
    var detail:String {
        let change = moving ?
            ui("移动已加入的 \(prepared.count) 段，不会重复添加。","Move the \(prepared.count) added clips without duplicating them.") :
            ui("准备按这个顺序插入 \(prepared.count) 段。","Ready to insert \(prepared.count) clips in this order.")
        let shift = edit.ripple ?
            String(format:ui("从 %@ 起，后面的内容顺移 %.1f 秒。","At %@, ripple later material by %.1f s."),time,edit.duration) :
            ui("从 \(time) 开始。","Starting at \(time).")
        return change + ui(""," ") + shift + (breathNote.isEmpty ? "" : "\n"+breathNote)
    }
}
