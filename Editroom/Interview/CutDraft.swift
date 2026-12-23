import Foundation

struct CutRange: Codable, Equatable {
    let first: String
    let last: String
}

struct CutJoin: Codable, Equatable {
    let kind: String
    let targetMs: Int?
    let reason: String
    enum CodingKeys: String, CodingKey { case kind = "class", targetMs, reason }
    func validate() throws {
        guard ["intra","between","filler","reformulation","emphasis","preserve"].contains(kind),
              kind == "preserve" ? targetMs == nil : (0...2000).contains(targetMs ?? -1),
              CutSelection.reason(reason) else { throw MCPToolError("接缝类别、理由或时长无效。") }
    }
}

struct CutExclusion: Codable, Equatable {
    let range: CutRange
    let reason: String
    let join: CutJoin
}

struct CutBlock: Codable, Equatable {
    var segmentID: String
    let occurrenceID: String
    let candidateID: String
    let keep: CutRange
    var protect: [CutRange]
    var exclude: [CutExclusion]
    var joinAfter: CutJoin?
    var reason: String
    func named(_ name: String) -> Self { var copy = self; copy.segmentID = name; return copy }
}

struct CutSelection: Codable, Equatable {
    let schemaVersion: Int
    let resultSetID: String
    let blocks: [CutBlock]

    static func reason(_ s: String) -> Bool {
        s.count <= 512 && !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Round-trip strict v1. JSONDecoder alone silently accepts unknown keys and nulls.
    static func parse(_ json: [String: Any]) throws -> Self {
        let bytes = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        guard let value = try? JSONDecoder().decode(Self.self, from: bytes),
              value.schemaVersion == 1, (1...100).contains(value.blocks.count),
              let encoded = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(value)),
              try JSONSerialization.data(withJSONObject: encoded, options: [.sortedKeys]) == bytes
        else { throw MCPToolError("选段不符合 selection-v1，不能添加未声明的字段。") }
        var ids = [value.resultSetID]
        for b in value.blocks {
            ids += [b.segmentID, b.candidateID, b.occurrenceID]
            for r in [b.keep] + b.protect + b.exclude.map(\.range) { ids += [r.first, r.last] }
            guard reason(b.reason), b.exclude.allSatisfy({ reason($0.reason) }) else { throw MCPToolError("请说明选段理由。") }
            try b.joinAfter?.validate()
            for e in b.exclude { try e.join.validate() }
        }
        guard ids.allSatisfy({ (1...256).contains($0.count) && !$0.contains(where: \.isWhitespace) }) else {
            throw MCPToolError("选段的 ID 不能为空或含空格。")
        }
        return value
    }
}

struct CutRecipe: Codable, Equatable {
    var blocks: [CutBlock]
    var maximumMs: Int
    var required: [String] = []
    var locked: [String] = []
    // Host-only intervals. The model cannot move a previously accepted boundary
    // as a side effect of proposing a new neighbour.
    var fixed: [String:[Range<Int>]] = [:]
}

struct CutSegment: Codable, Equatable, Identifiable {
    let id: String
    let candidateID: String
    let text: String
    let recordIn: Int
    let frames: Int
    let intervals: [Range<Int>]
    let difference: String
    var risks: [String]
}

struct CutPlan {
    let project: Project
    let segments: [CutSegment]
    let warnings: [String]
    let digest: String
    let total: Int
    let limit: Int
    var clips: [Clip] { project.clips }
    var canApply: Bool { total <= limit }
}

struct CutDraft {
    let id: String
    let version: Int
    let recipe: CutRecipe
    var plan: CutPlan
    private(set) var translatedLanguage:String?
    private(set) var editDigest:String?
    let evidence: InterviewEvidence
    var heard = Set<String>()
    var isPreviewed: Bool { heard.isSuperset(of: plan.segments.map(\.id)) }
    var duration: Double { evidence.time.seconds(plan.total) }
    var key: String { "\(id)/\(version)" }

    /// Bind audition to the exact subtitle data that will land. A fresh translation
    /// invalidates previous playback and never authorizes a different edit.
    private static func subtitleDigest(_ project:Project,base:String) throws -> String {
        let encode = JSONEncoder()
        encode.outputFormatting = [.sortedKeys]
        var data = Data(base.utf8)
        data.append(try encode.encode(project.captionTracks))
        for clip in project.clips {
            data.append(Data(clip.id.uuidString.utf8))
            data.append(try encode.encode(clip.captionSheet))
            for t in project.captionTracks where t.role != .original {
                data.append(try encode.encode(clip.captionDubs?[t.id]))
            }
        }
        return CutHash.bytes(data)
    }
    func translated(_ p:Project,language:String) throws -> Self {
        guard p.clips.map(\.id) == plan.project.clips.map(\.id),
              p.clips.map(\.sourceStart) == plan.project.clips.map(\.sourceStart),
              p.clips.map(\.duration) == plan.project.clips.map(\.duration),
              p.captionTracks.contains(where:{$0.role == .translation && $0.language == language}) else { throw MCPToolError("invalid_draft_translation") }
        var copy = self
        copy.translatedLanguage = language
        copy.editDigest = editDigest ?? plan.digest
        copy.plan = CutPlan(project:p,segments:plan.segments,warnings:plan.warnings,
                            digest:try Self.subtitleDigest(p,base:editDigest ?? plan.digest),total:plan.total,limit:plan.limit)
        copy.heard = []
        return copy
    }
    func matches(_ compiled:CutPlan) throws -> Bool {
        if let editDigest {
            guard compiled.digest == editDigest else { return false }
            return try Self.subtitleDigest(plan.project,base:editDigest) == plan.digest
        }
        return compiled.digest == plan.digest
    }

    /// Local, non-generative changes must not silently drop a translated track
    /// or submit previously approved text to a service again. New clip UUIDs are
    /// expected when compiling, so match by segment + source + relative position.
    func carryingTranslation(from previous:Self) throws -> Self {
        guard let language = previous.translatedLanguage else { return self }
        let prior = previous.plan.project
        var next = plan.project
        let fault = MCPToolError(ui("译文的源范围已改变，原双语草稿已保留。","Source range changed. The bilingual draft is unchanged."))
        var covered = Set<UUID>()
        for row in plan.segments {
            guard let original = previous.plan.segments.first(where:{$0.id == row.id}),
                  original.intervals == row.intervals else { throw fault }
            let start = evidence.time.seconds(row.recordIn)
            let end = evidence.time.seconds(row.recordIn+row.frames)
            let oldStart = evidence.time.seconds(original.recordIn)
            for i in next.clips.indices {
                let c = next.clips[i]
                guard c.kind == .audio, c.start >= start-0.00001, c.start < end-0.00001 else { continue }
                let options = prior.clips.filter {
                    $0.kind == .audio && $0.trackID == c.trackID && $0.assetID == c.assetID &&
                    abs($0.start-oldStart-(c.start-start)) < 0.00001 && abs($0.duration-c.duration)<0.00001 &&
                    abs($0.sourceStart-c.sourceStart) < 0.00001
                }
                guard options.count == 1, let before = options.first else { throw fault }
                next.clips[i].captionSheet = before.captionSheet
                next.clips[i].captionDubs = before.captionDubs
                covered.insert(c.id)
            }
        }
        guard next.clips.allSatisfy({ $0.kind != .audio || covered.contains($0.id) }) else { throw fault }
        next.captions = prior.captions
        next.captionAlternates = prior.captionAlternates
        next.captionOrder = prior.captionOrder
        return try translated(next,language:language)
    }

    func restored(after draft:Self) -> Self {
        var next = Self(id:draft.id,version:draft.version+1,recipe:recipe,plan:plan,evidence:evidence)
        next.editDigest = editDigest
        next.translatedLanguage = translatedLanguage
        return next
    }

    func removing(segmentID id: String) throws -> Self {
        guard let i = recipe.blocks.firstIndex(where:{ $0.segmentID == id }) else {
            throw MCPToolError("没有这一段。请按当前草稿的段号选择。")
        }
        guard recipe.blocks.count > 1 else { throw MCPToolError("只剩一段。如需清空，请点「丢弃」。") }
        guard !recipe.locked.contains(id), recipe.blocks[i].protect.isEmpty else {
            throw MCPToolError("locked_object：这一段被锁定或含有必留词，请先核对。")
        }
        var reduced = recipe
        reduced.blocks.remove(at:i)
        return try Self.make(reduced,in:evidence,replacing:self).carryingTranslation(from:self)
    }

    static func make(_ recipe: CutRecipe, in evidence: InterviewEvidence, replacing old: Self? = nil) throws -> Self {
        var recipe = recipe
        recipe.fixed = [:]
        if let old {
            let extendsPicks: Bool
            if case .excerpts(let before) = old.evidence.scope, case .excerpts(let now) = evidence.scope {
                extendsPicks = now.starts(with:before) && old.evidence.stamp == evidence.stamp &&
                    old.evidence.transcriptRevision == evidence.transcriptRevision && old.evidence.files == evidence.files &&
                    old.evidence.doc.assetID == evidence.doc.assetID && evidence.candidates.starts(with:old.evidence.candidates)
            } else { extendsPicks = false }
            guard old.evidence.resultSet == evidence.resultSet || extendsPicks else {
                throw MCPToolError("stale：追改来源已变化。")
            }
            for block in recipe.blocks where old.recipe.blocks.contains(block) {
                recipe.fixed[block.segmentID] = old.plan.segments.first(where: { $0.id == block.segmentID })?.intervals
            }
        }
        let plan = try CutCompiler.compile(recipe, in: evidence, previous: old?.plan)
        var keep = Set<String>()
        if let old {
            for (i,s) in plan.segments.enumerated() where s.difference == "unchanged" || s.difference == "shifted_only" {
                // Even an unchanged last segment needs a listen if its previous
                // neighbour was removed. Compare actual neighbours, not ordinals.
                guard old.heard.contains(s.id), let j = old.plan.segments.firstIndex(where:{ $0.id == s.id }) else { continue }
                func sameNeighbour(_ step: Int) -> Bool {
                    let a = plan.segments, b = old.plan.segments
                    if !a.indices.contains(i+step) { return !b.indices.contains(j+step) }
                    return b.indices.contains(j+step) && a[i+step].id == b[j+step].id &&
                        ["unchanged","shifted_only"].contains(a[i+step].difference)
                }
                if sameNeighbour(-1) && sameNeighbour(1) { keep.insert(s.id) }
            }
        }
        return Self(id: old?.id ?? UUID().uuidString, version: (old?.version ?? 0) + 1,
                    recipe: recipe, plan: plan, evidence: evidence, heard: keep)
    }
}
