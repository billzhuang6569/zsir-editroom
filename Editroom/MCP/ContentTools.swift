import Foundation

extension MCPTools {
    static var contentNames: Set<String> {
        Set(contentDefinitions.compactMap { $0["name"] as? String })
    }

    static var contentDefinitions: [[String: Any]] {
        let source = str("Library asset UUID, or timeline (default). A timeline selection copies the existing edit across tracks.")
        let span: [String: Any] = ["source": source, "first": str("First word id"), "last": str("Last word id, inclusive")]
        let page: [String: Any] = ["source": source, "offset": num("Zero-based result offset"), "limit": num("1–200, default 60")]
        return [
            tool("get_content", "读取文稿", "Read timed words and Markdown marks. Ids are scoped to the requested source.", page, readOnly: true),
            tool("search_content", "搜索文稿", "Search literal speech, including phrases across words. Returns exact word spans.",
                 page.merging(["query": str("Phrase to match"), "usage": ["type":"string","enum":["all","used","unused"]]]) { a,_ in a },
                 required: ["query"], readOnly: true),
            tool("get_content_selection", "读取文稿选区", "Read the user's current selection, if still valid.", readOnly: true),
            tool("get_content_usage", "查看选段使用位置", "Return timeline occurrences for selected words.", span, required:["first","last"], readOnly:true),
            tool("select_content", "选中文稿", "Select a timed range in the inspector without changing media.", span, required:["first","last"]),
            tool("reveal_content", "定位原话", "Seek to an occurrence of the first selected word.",
                 span.merging(["occurrence": num("Zero-based occurrence, required when repeated")]) { a,_ in a }, required:["first","last"]),
            tool("format_content", "调整文稿格式", "Apply Markdown styling, never edit speech or captions. Headings, quote and list affect full paragraphs.",
                 span.merging(["style":["type":"string","enum":ContentDocument.inline + ContentDocument.blocks + ["clear"]],
                               "enabled":["type":"boolean","description":"Apply inline style (default true), false removes it."]]) { a,_ in a },
                 required:["first","last","style"]),
            tool("plan_content_edit", "预览选段插入", "Plan a copy. Default append. At occupied positions later tracks shift together. Only the most recent plan remains valid.",
                 span.merging(["at":num("Destination seconds. Omit to append.")]) { a,_ in a },required:["first","last"]),
            tool("apply_content_edit", "应用选段插入", "Apply the exact plan once. Only after user authorization. Review ripple and tracks first.",
                 ["plan_id":str("From plan_content_edit"), "confirm":["type":"boolean","description":"True only when the user authorized the planned edit."]],
                 required:["plan_id","confirm"])
        ]
    }

    static func contentCall(_ name: String, _ args: [String: Any], _ model: EditorModel,
                            _ who: String, _ draft: MCPDraft?) async throws -> [String: Any] {
        let p = draft?.project ?? model.project
        let session = model.contentSession
        if args["use_marked_range"] as? Bool == true,["get_content_selection","plan_content_edit"].contains(name) {
            guard args["first"] == nil,args["last"] == nil,draft == nil else { throw MCPToolError("conflicting_source_range") }
            let mark = try model.explicitSource()
            if let id = args["source"] as? String,UUID(uuidString:id) != mark.id { throw MCPToolError("conflicting_source_range") }
            var info:[String:Any] = ["selected":true,"source":mark.id.uuidString,"start":mark.from,"end_exclusive":mark.until,"duration":mark.length(p.fps)]
            if name == "plan_content_edit" {
                guard args["at"] == nil || args["at"] is NSNumber else { throw MCPToolError("invalid_destination") }
                let t = (args["at"] as? NSNumber)?.doubleValue ?? p.duration
                let (next,clips) = try model.stagingSource(mark,at:t)
                let id = UUID().uuidString
                session.plan = nil
                session.markedPlan = (id,mark,t,next,clips)
                info["at"] = clips.first?.start;info["plan_id"] = id
                info["ripple_all_tracks"] = false
                info["tracks"] = clips.map(\.trackID.uuidString)
            }
            return info
        }
        if name == "apply_content_edit", let marked = session.markedPlan, args["plan_id"] as? String == marked.id {
            guard args["confirm"] as? Bool == true,draft?.isTransaction == true,
                  try model.explicitSource() == marked.source, model.project == p else { throw MCPToolError("stale_source_plan") }
            try await perform([.change(nil,"Insert selected I/O") { project in
                if project == p { project = marked.output }
            }],model,who,draft)
            return ["inserted":marked.clips.map(\.id.uuidString),"at":p.snapFrame(marked.at),"duration":marked.source.length(p.fps)]
        }
        if name == "apply_content_edit" {
            guard args["confirm"] as? Bool == true, let plan = session.plan,
                  plan.id == args["plan_id"] as? String, plan.draft == (draft?.isTransaction == true ? nil : draft?.token), plan.base == p else {
                throw MCPToolError("未确认或方案已过期，请重新预览。")
            }
            _ = try plan.selection.checked(in: model.contentDocument(plan.selection.assetID, project: p))
            try model.checkContentMedia(plan.operation, in: p)
            if draft?.isTransaction != true { session.plan = nil }
            var after = p
            model.applyContent(plan.operation,to:&after)
            let result = after
            try await perform([.change(nil, "插入文稿选段") { project in
                if project == p { project = result }
            }], model, who, draft)
            let landed = Set((draft?.project ?? model.project).clips.map(\.id))
            guard plan.operation.clips.allSatisfy({ landed.contains($0.id) }) else {
                throw MCPToolError("未应用选段，工程已变化。")
            }
            return ["inserted": plan.operation.clips.map { $0.id.uuidString }, "at": plan.operation.start]
        }
        if name == "get_content_selection" {
            guard let s = session.selection else { return ["selected":false] }
            let doc = model.contentDocument(s.assetID, project:p)
            _ = try s.checked(in: doc)
            return ["selected":true,"source":doc.key,"first":s.first,"last":s.last,"text":s.text,"start":s.start,"end":s.end]
        }
        let source = args["source"] as? String ?? "timeline"
        let asset = UUID(uuidString: source)
        guard (args["source"] == nil || args["source"] is String), source == "timeline" || p.asset(asset) != nil else {
            throw MCPToolError("source 应为 timeline 或当前工程的素材 ID。")
        }
        let doc = model.contentDocument(asset, project:p)
        let ids = InterviewEvidence.tokens(doc)
        func token(_ i: Int) -> String { ids[i] }
        func occurrence(_ i: Int) -> String {
            doc.assetID.map { "src_" + $0.uuidString } ?? ("occ_" + doc.words[i].owner.prefix(while:{ $0 != "/" }))
        }
        func summary(_ r: Range<Int>) -> [String: Any] {
            let s = ContentSelection(doc,r)
            return ["first":s.first,"last":s.last,"start":s.start,"end":s.end,"text":s.text,
                    "occurrenceID":occurrence(r.lowerBound),"firstToken":token(r.lowerBound),"lastToken":token(r.upperBound-1),
                    "used":doc.words[r].contains { !$0.uses.isEmpty }]
        }
        func page(_ total: Int, make: (Int) -> [String: Any]) -> [String: Any] {
            let first = min(total,max(0,args["offset"] as? Int ?? 0))
            let end = min(total,first + min(200,max(1,args["limit"] as? Int ?? 60)))
            return ["status":"ok","error":NSNull(),"warnings":[String](),"revision":model.cutStamp.revision,"source":doc.key,"total":total,"offset":first,"items":(first..<end).map(make)]
        }
        if name == "get_content" {
            return page(doc.words.count) { i in
                let w = doc.words[i]
                return ["id":w.id,"tokenID":token(i),"occurrenceID":occurrence(i),"text":w.text,"start":w.start,"end":w.end,"uses":w.uses,"marks":w.marks,"paragraph":w.paragraph]
            }
        }
        if name == "search_content" {
            guard let q = args["query"] as? String, !q.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
                throw MCPToolError("请输入搜索文字。")
            }
            let filter = args["usage"] as? String ?? "all"
            var text = "", positions: [Int] = []
            for (i,w) in doc.words.enumerated() {
                let piece = (w.space ? " " : "") + w.text
                text += piece
                positions.append(contentsOf: repeatElement(i, count: piece.utf16.count))
            }
            let ns = text as NSString
            var offset = 0, matches: [Range<Int>] = []
            while offset < ns.length {
                let hit = ns.range(of:q,options:.caseInsensitive,range:NSRange(location:offset,length:ns.length-offset))
                guard hit.location != NSNotFound, hit.length > 0 else { break }
                offset = NSMaxRange(hit)
                let r = positions[hit.location]..<(positions[offset-1]+1)
                let used = doc.words[r].contains { !$0.uses.isEmpty }
                if filter == "all" || filter == (used ? "used":"unused") { matches.append(r) }
            }
            return page(matches.count) { summary(matches[$0]) }
        }
        let range = try doc.resolve(args["first"] as? String ?? "", args["last"] as? String ?? "")
        let s = ContentSelection(doc,range)
        var result = summary(range)
        result["source"] = doc.key
        switch name {
        case "get_content_usage":
            result["words"] = doc.words[range].map { ["id":$0.id,"times":$0.uses] as [String:Any] }
        case "select_content", "reveal_content":
            guard draft == nil || draft?.project == model.project else {
                throw MCPToolError("草稿与当前工程不同，不能在当前窗口定位。请直接使用选区 ID。")
            }
            if name == "reveal_content" {
                let uses = doc.words[range.lowerBound].uses
                let index = args["occurrence"] as? Int ?? (uses.count == 1 ? 0 : -1)
                guard uses.indices.contains(index) else { throw MCPToolError("请先查询使用位置并指定 occurrence。") }
                model.jumpContent(to:uses[index])
                result["position"] = uses[index]
            }
            model.revealContent(doc,s)
        case "format_content":
            let style = args["style"] as? String ?? ""
            var modified = p
            try doc.format(range,style,enabled:args["enabled"] as? Bool ?? true,in:&modified)
            let styles = modified.contentStyles
            if styles != p.contentStyles {
                try await perform([.change(nil,"文稿排版") { project in
                    if project == p { project.contentStyles = styles }
                }],model,who,draft)
                guard (draft?.project ?? model.project).contentStyles == styles else { throw MCPToolError("排版未应用，请刷新文稿。") }
            }
            result["style"] = style
        case "plan_content_edit":
            guard args["at"] == nil || args["at"] is NSNumber else { throw MCPToolError("at 必须是秒数。") }
            let t = (args["at"] as? NSNumber)?.doubleValue ?? p.duration
            let edit = try ContentEdit(p,selection:s,at:t)
            try model.checkContentMedia(edit,in:p)
            let id = UUID().uuidString
            session.markedPlan = nil
            session.plan = .init(id:id,base:p,selection:s,operation:edit,draft:draft?.token)
            result["plan_id"] = id
            result["at"] = edit.start
            result["duration"] = edit.duration
            result["ripple_all_tracks"] = edit.ripple
            result["tracks"] = edit.clips.map { ["track_id":$0.trackID.uuidString,"type":$0.kind == .audio ? "audio":"picture"] }
        default: throw MCPToolError("未知的文稿操作。")
        }
        return result
    }
}
