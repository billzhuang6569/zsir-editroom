import Foundation

/// Read-only discovery over the project's media and this timeline's conversation.
@MainActor
struct AgentDiscovery {
    enum Scope: Hashable {
        case current, selection, timeline, assets([UUID]), project(Int)

        var kind: String {
            switch self {
            case .current: return "current"
            case .selection: return "selection"
            case .timeline: return "timeline"
            case .assets: return "assets"
            case .project: return "project"
            }
        }

        static func requested(_ args:[String:Any], default fallback:Self) throws -> Self {
            let ids: [UUID]
            if let raw = args["sourceIDs"] {
                guard let values = raw as? [String], !values.isEmpty, values.count <= 12 else { throw invalidScope }
                ids = values.compactMap(UUID.init(uuidString:))
                guard ids.count == values.count, Set(ids).count == ids.count else { throw invalidScope }
            } else { ids = [] }
            let raw = args["scope"]
            guard raw == nil || raw is String else { throw invalidScope }
            let kind = raw as? String ?? (ids.isEmpty ? nil : "assets")
            let offset = args["assetOffset"]
            guard offset == nil || kind == "project" else { throw invalidScope }
            if kind == "assets", offset == nil, !ids.isEmpty { return .assets(ids) }
            guard ids.isEmpty else { throw invalidScope }
            switch kind {
            case nil: return fallback
            case "current": return .current
            case "selection": return .selection
            case "timeline": return .timeline
            case "project":
                guard offset == nil || (offset as? Int).map({ $0 >= 0 }) == true else { throw invalidScope }
                return .project(offset as? Int ?? 0)
            default: throw invalidScope
            }
        }

        private static var invalidScope: MCPToolError {
            MCPToolError(ui("请指定有效的检索范围。素材检索须提供 1 至 12 个素材 ID。","Choose a valid search scope. An asset search takes 1–12 source IDs."))
        }
    }

    struct Page {
        let sources: AgentSources?
        let data: [String:Any]
    }

    struct SearchRecord {
        let scope: String
        let label: String
        let sourceIDs: [UUID]
        let candidateCount: Int
        let readCount: Int
        let assetOffset: Int?
        let nextAssetOffset: Int?

        var data:[String:Any] {
            var out:[String:Any] = ["scope":scope,"label":label,"sourceIDs":sourceIDs.map(\.uuidString),
                                    "candidateCount":candidateCount,"readCount":readCount]
            out["assetOffset"] = assetOffset
            out["nextAssetOffset"] = nextAssetOffset
            return out
        }
    }

    let context: AgentTurnContext
    let assets: [MediaAsset]
    let timelineAssets: Set<UUID>
    let recent: [UUID]
    let deliveries: [AgentDelivery]
    let previousSearches: [SearchRecord]

    init(on model:EditorModel, context:AgentTurnContext, messages:[InterviewSession.Message], active:AgentDelivery?) {
        self.context = context
        assets = model.project.assets
        timelineAssets = Set(model.project.clips.compactMap(\.assetID))

        var seenLists = Set<UUID>()
        deliveries = ([active].compactMap { $0 } + messages.reversed().compactMap(\.delivery)).filter {
            $0.stamp.projectID == context.stamp.projectID && $0.stamp.slot == context.stamp.slot &&
            seenLists.insert($0.listID).inserted
        }
        previousSearches = messages.reversed().prefix(8).flatMap(\.searches).prefix(12).map { $0 }
        let ids = Set(model.project.assets.map(\.id))
        var seen = Set<UUID>()
        var recentIDs = context.references.map(\.assetID)
        for message in messages.reversed().prefix(8) {
            recentIDs += message.references.map(\.assetID)
            recentIDs += message.searches.flatMap(\.sourceIDs)
        }
        for list in deliveries.prefix(6) {
            recentIDs += list.references.map(\.assetID)
            recentIDs += list.rows.compactMap { $0.item.selection.assetID }
        }
        recent = recentIDs.filter { ids.contains($0) && seen.insert($0).inserted }
    }

    func summary(on model:EditorModel) -> [String:Any] {
        let recent = recent.prefix(6).compactMap { model.project.asset($0) }
        let shown = Set(recent.map(\.id))
        var data:[String:Any] = [
            "availableScopes":["current","selection","timeline","assets","project"],
            "selection":Self.label(context.nativeSelection),
            "assetCount":assets.count,
            "timelineAssetCount":timelineAssets.count,
            "recentSources":recent.map { mediaData($0,on:model) },
            "availableSources":Array(assets.lazy.filter { !shown.contains($0.id) }.prefix(6)).map { mediaData($0,on:model) },
            "recentLists":deliveries.prefix(6).map(Self.listSummary),
            "previousSearches":previousSearches.map(\.data)
        ]
        if let selected = try? context.nativeSelection.get() {
            data["selectionKind"] = Self.kind(selected)
            data["hasSelection"] = selected != .timeline
        } else {
            data["hasSelection"] = !context.selectedSourceIDs.isEmpty
        }
        data["selectedSourceIDs"] = context.selectedSourceIDs.prefix(32).map(\.uuidString)
        data["selectedSourceCount"] = context.selectedSourceIDs.count
        return data
    }

    func listMedia(_ args:[String:Any], on model:EditorModel) -> [String:Any] {
        let query = String((args["query"] as? String ?? "").prefix(120)).trimmingCharacters(in:.whitespacesAndNewlines)
        let matches = query.isEmpty ? assets : assets.filter { $0.name.localizedCaseInsensitiveContains(query) }
        let offset = min(matches.count,max(0,args["offset"] as? Int ?? 0))
        let limit = min(32,max(1,args["limit"] as? Int ?? 12))
        let page = matches.dropFirst(offset).prefix(limit)
        var out:[String:Any] = ["items":page.map { mediaData($0,on:model) },"total":matches.count,"offset":offset]
        if offset + page.count < matches.count { out["nextOffset"] = offset + page.count }
        return out
    }

    func readList(_ args:[String:Any], on model:EditorModel) throws -> [String:Any] {
        let list: AgentDelivery?
        if let raw = args["listID"] {
            guard let value = raw as? String, let id = UUID(uuidString:value) else { throw AgentBoard.stale }
            list = deliveries.first { $0.listID == id }
        } else { list = deliveries.first }
        guard let list else {
            if args["listID"] != nil { throw AgentBoard.stale }
            return ["items":[[String:Any]](),"total":0]
        }

        let offset = min(list.rows.count,max(0,args["offset"] as? Int ?? 0))
        let limit = min(32,max(1,args["limit"] as? Int ?? 12))
        let page = list.rows.dropFirst(offset).prefix(limit)
        var out = Self.listSummary(list)
        out["offset"] = offset
        out["currentRevision"] = list.stamp == context.stamp
        out["items"] = page.enumerated().map { index,row -> [String:Any] in
            let sourceID = row.item.selection.assetID
            var out:[String:Any] = ["position":offset+index+1,"rowID":row.id.uuidString,"text":String(row.text.prefix(600)),
                                     "domain":sourceID == nil ? "timeline" : "source",
                                     "startMs":Self.ms(row.candidate.start),"endMs":Self.ms(row.candidate.end)]
            out["sourceID"] = sourceID?.uuidString
            out["reason"] = row.candidate.reason
            if let sourceID { out["source"] = model.project.asset(sourceID)?.name }
            return out
        }
        if offset + page.count < list.rows.count { out["nextOffset"] = offset + page.count }
        return out
    }

    func page(_ scope:Scope, on model:EditorModel) throws -> Page {
        switch scope {
        case .current: throw AgentBoard.stale
        case .selection:
            if context.selectedSourceIDs.count > 1, case .failure = context.nativeSelection {
                guard context.selectedSourceIDs.count <= 12 else {
                    throw MCPToolError(ui("选中的素材超过 12 个，请按素材 ID 分批查找。","Search selected sources in groups of up to 12 IDs."))
                }
                return try assetPage(scope, ids:context.selectedSourceIDs,on:model)
            }
            let selected = try context.nativeSelection.get()
            if selected == .timeline {
                return Page(sources:nil,data:["scopeKind":"selection","scope":"发送时选区","sourceIDs":[String](),
                    "transcriptUnavailable":ui("发送时没有选区。","There was no selection when this message was sent.")])
            }
            return document(scope,in:selected,on:model)
        case .timeline: return document(scope,in:.timeline,on:model)
        case .assets(let ids): return try assetPage(scope,ids:ids,on:model)
        case .project(let offset):
            let page = assets.dropFirst(min(assets.count,offset)).prefix(12)
            var metadata:[String:Any] = ["assetOffset":offset,"totalAssets":assets.count]
            if offset + page.count < assets.count { metadata["nextAssetOffset"] = offset + page.count }
            return try assetPage(scope,ids:page.map(\.id),metadata:metadata,on:model)
        }
    }

    private func document(_ scope:Scope, in range:InterviewScope, on model:EditorModel) -> Page {
        var data:[String:Any] = ["scopeKind":scope.kind,"scope":Self.label(.success(range)),
                                 "sourceIDs":range.sourceID.map { [$0.uuidString] } ?? []]
        do {
            let evidence = try model.interviewEvidence(scope:range)
            let sources = AgentSources(evidence)
            let ids = Self.sourceIDs(sources)
            data["sourceIDs"] = ids.prefix(32).map(\.uuidString)
            data["sourceCount"] = ids.count
            return Page(sources:sources,data:data)
        } catch {
            data["transcriptUnavailable"] = InterviewSession.message(error)
            return Page(sources:nil,data:data)
        }
    }

    private func assetPage(_ scope:Scope, ids:[UUID], metadata:[String:Any] = [:], on model:EditorModel) throws -> Page {
        guard ids.allSatisfy({ model.project.asset($0) != nil }) else { throw AgentBoard.stale }
        var docs: [InterviewEvidence] = []
        var skipped: [UUID] = []
        for id in ids {
            if let asset = model.project.asset(id), asset.kind != .image,
               let evidence = try? model.interviewEvidence(scope:.asset(id)), !evidence.candidates.isEmpty {
                docs.append(evidence)
            } else { skipped.append(id) }
        }
        var data = metadata
        data["scopeKind"] = scope.kind
        data["scope"] = scope.kind == "project" ? "项目素材" : "指定素材"
        data["checkedAssetCount"] = ids.count
        data["sourceIDs"] = docs.compactMap { $0.scope.sourceID?.uuidString }
        data["skippedSourceIDs"] = skipped.map(\.uuidString)
        if docs.isEmpty { data["transcriptUnavailable"] = ui("这一页没有可用的原话。","This set of sources has no available transcript.") }
        return Page(sources:docs.first.map { AgentSources($0,others:Array(docs.dropFirst())) },data:data)
    }

    static func sourceIDs(_ sources:AgentSources) -> [UUID] {
        var seen = Set<UUID>()
        var ids: [UUID] = []
        for evidence in sources.all {
            let used: [UUID]
            if let id = evidence.scope.sourceID { used = [id] }
            else {
                let occurrences = Set(evidence.candidates.compactMap { UUID(uuidString:String($0.occurrence.dropFirst(4))) })
                used = evidence.project.clips.compactMap { occurrences.contains($0.id) ? $0.assetID : nil }
            }
            for id in used where seen.insert(id).inserted { ids.append(id) }
        }
        return ids
    }

    static func label(_ result:Result<InterviewScope,Error>) -> String {
        guard let scope = try? result.get() else { return "选区不可用" }
        switch scope {
        case .timeline: return "当前时间线"
        case .range(let a,let b): return "时间线选区 \(InterviewEvidence.clock(a)) – \(InterviewEvidence.clock(b))"
        case .asset: return "当前素材"
        case .words: return "文稿选区"
        case .excerpts: return "文稿手选"
        }
    }

    private static func kind(_ scope:InterviewScope) -> String {
        switch scope {
        case .timeline: return "none"
        case .asset: return "asset"
        case .range: return "range"
        case .words,.excerpts: return "words"
        }
    }

    private static func ms(_ seconds:Double) -> Int {
        guard seconds.isFinite, (0...1e9).contains(seconds) else { return 0 }
        return Int((seconds*1000).rounded())
    }

    private static func listSummary(_ list:AgentDelivery) -> [String:Any] {
        ["listID":list.listID.uuidString,"total":list.rows.count,"draft":list.isDraft,
         "sourceIDs":list.sources.compactMap { $0.scope.sourceID?.uuidString }]
    }

    private func mediaData(_ asset:MediaAsset, on model:EditorModel) -> [String:Any] {
        // A directory lookup must not lay out subtitle blocks for every long recording.
        let saved = model.project.sourceCaptions?[asset.id]
        let hasTranscript = asset.kind != .image && (saved?.cues.isEmpty == false ||
            (saved?.partial != false && !SourceCaptions.speech(in:model.project,asset:asset,
                transcript:model.contentTranscript(asset),firstStream:model.media.runtimes[asset.id]?.audioStreams.first?.id).0.isEmpty))
        return ["sourceID":asset.id.uuidString,"name":String(asset.name.prefix(160)),"kind":asset.kind.rawValue,
                "durationMs":Self.ms(asset.duration),"hasAudio":asset.kind == .audio || asset.hasAudio,
                "hasTranscript":hasTranscript,"onTimeline":timelineAssets.contains(asset.id)]
    }
}

/// A scoped read cursor belongs to a single caller and snapshot. It resolves the
/// same tools for the built-in dialog and registered MCP clients.
@MainActor
final class AgentDiscoveryReads {
    let discovery: AgentDiscovery
    private let external: Bool
    private let namespace = String(UUID().uuidString.prefix(8))
    private(set) var hasContext = false
    private(set) var scope = AgentDiscovery.Scope.current
    private(set) var searches:[AgentDiscovery.SearchRecord] = []
    private var pages:[AgentDiscovery.Scope:AgentDiscovery.Page]
    private var turns:[AgentDiscovery.Scope:InterviewTurn] = [:]
    var turn:InterviewTurn? { turns[scope] }
    var problems:[String] { turns.values.flatMap(\.problems) }

    init(discovery:AgentDiscovery, initial:InterviewTurn?, initialScope:InterviewScope? = nil, external:Bool = false) {
        self.discovery = discovery
        self.external = external
        let ids = initial.map { AgentDiscovery.sourceIDs($0.sources) } ?? []
        var metadata:[String:Any] = [
            "scopeKind":"current",
            "scope":initial?.evidence.title ?? AgentDiscovery.label(initialScope.map { .success($0) } ?? discovery.context.selection),
            "sourceIDs":ids.prefix(32).map(\.uuidString),
            "sourceCount":ids.count
        ]
        if initial == nil { metadata["transcriptUnavailable"] = ui("当前范围没有可用原话。","The current range has no available transcript.") }
        pages = [.current:AgentDiscovery.Page(sources:initial?.sources,data:metadata)]
        turns[.current] = initial
    }

    static let tools: Set<String> = ["get_context","search_segments","search_content","get_content","list_media","read_list"]

    func turn(forResultSetID id:String) -> InterviewTurn? {
        turns.values.first { $0.wireResultSetID == id }
    }

    func activate(resultSetID id:String, allowScopeChange:Bool) throws -> InterviewTurn {
        guard let match = turns.first(where:{ $0.value.wireResultSetID == id }),
              scope == match.key || allowScopeChange else { throw AgentBoard.stale }
        scope = match.key
        return match.value
    }

    func call(_ name:String,_ args:[String:Any],on model:EditorModel,allowScopeChange:Bool = true,
              discovery override:AgentDiscovery? = nil) throws -> [String:Any] {
        guard hasContext || name == "get_context" else { throw MCPToolError("请先 get_context。") }
        let metadataSource = override ?? discovery
        switch name {
        case "list_media": return metadataSource.listMedia(args,on:model)
        case "read_list": return try metadataSource.readList(args,on:model)
        default: break
        }
        let boundScope = (args["resultSetID"] as? String).flatMap { id in
            turns.first { $0.value.wireResultSetID == id }?.key
        }
        let next = try AgentDiscovery.Scope.requested(args,default:boundScope ?? scope)
        guard next == scope || allowScopeChange else { throw AgentBoard.stale }
        if args["resultSetID"] != nil, boundScope != next { throw AgentBoard.stale }
        if pages[next] == nil {
            let page = try discovery.page(next,on:model)
            pages[next] = page
            if let sources = page.sources {
                let initial = turns[.current]
                let scoped = InterviewTurn(evidence:sources.primary,prompt:initial?.prompt ?? (external ? "剪一版" : ""),
                                           external:external,others:sources.additional,countLimit:initial?.countLimit,
                                           wireNamespace:"q\(namespace)\(pages.count)")
                _ = try scoped.call("get_context",[:])
                turns[next] = scoped
            }
        }
        let current = turns[next]
        let metadata = pages[next]?.data ?? [:]
        let search = name == "search_segments" || name == "search_content"
        var answer:[String:Any]
        if let current {
            answer = try current.call(name,args)
        } else if name == "get_context" {
            answer = ["totalCandidates":0]
        } else if search {
            if name == "search_segments", args["mode"] as? String == "transcript" {
                answer = ["mode":"transcript","items":[[String:Any]](),"passages":[[String:Any]](),"total":0,"readWords":0,"offset":0]
            } else {
                answer = ["items":[[String:Any]](),"total":0,"readCount":0,"scopeCount":0]
            }
        } else {
            throw MCPToolError(metadata["transcriptUnavailable"] as? String ?? ui("当前范围没有检索结果。","Search this range first."))
        }
        answer.merge(metadata) { existing,_ in existing }
        scope = next
        if name == "get_context" {
            hasContext = true
            answer["discovery"] = metadataSource.summary(on:model)
        } else if search {
            let record = AgentDiscovery.SearchRecord(scope:next.kind,label:answer["scope"] as? String ?? current?.evidence.title ?? "",
                sourceIDs:(answer["sourceIDs"] as? [String] ?? []).compactMap(UUID.init(uuidString:)),
                candidateCount:current?.sources.count ?? 0,readCount:current?.readCount ?? 0,
                assetOffset:answer["assetOffset"] as? Int,nextAssetOffset:answer["nextAssetOffset"] as? Int)
            searches.removeAll {
                $0.scope == record.scope && $0.sourceIDs == record.sourceIDs && $0.assetOffset == record.assetOffset
            }
            searches.insert(record,at:0)
            if searches.count > 12 { searches.removeLast() }
        }
        return answer
    }

    func validate(on model:EditorModel,initialList:AgentBoard?) throws {
        if let initialList { try initialList.validate(on:model) }
        for (key,read) in turns where read.searched || read.produced {
            if key != .current || initialList == nil { try read.sources.validate(on:model) }
        }
    }
}
