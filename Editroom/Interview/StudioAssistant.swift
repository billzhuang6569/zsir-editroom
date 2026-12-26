import Foundation

/// A local attachment is scoped to a project and timeline. Only the opaque ID
/// and the count appear in model context. Never concatenate a script with a prompt.
struct InterviewAttachment {
    let id = UUID()
    let slot:String
    let projectID:String
    let created = Date()
    var reference:CaptionReference
    init(_ reference:CaptionReference,stamp:CutStamp) {
        slot = stamp.slot; projectID = stamp.projectID;self.reference = reference
    }
    func current(_ stamp:CutStamp) -> Bool {
        stamp.slot == slot && stamp.projectID == projectID && Date().timeIntervalSince(created) < 3600
    }
}

extension EditorModel {
    /// MCP and built-in requests must explicitly opt into a complete I/O pair.
    /// Do not fall through to the entire source when a mark is missing.
    func explicitSource(_ id:UUID? = nil) throws -> SourcePlacement {
        guard let a = selectedSource, id == nil || id == a.id,
              let range = browser.current(a,cutStamp,media), range.start != nil, range.end != nil,
              let request = markedPayload(id:a.id),case .marked(let marked) = request,
              validSourcePayload(request,checkFile:true) else {
            throw MCPToolError(ui("请在素材区选中一个在线素材，用 I 和 O 标好范围。","Select one online source and mark both I and O."))
        }
        return marked
    }

    func stagingSource(_ payload:SourcePlacement,at start:Double) throws -> (Project,[Clip]) {
        guard start.isFinite,start >= 0,validSourcePayload(.marked(payload),checkFile:true) else {
            throw MCPToolError(ui("入出点或素材已变化，请重新选段。","The marked range has changed. Select it again."))
        }
        var next = project
        let t = next.snapFrame(start), length = payload.length(next.fps)
        let v = next.freeTrack(.video,start:t,duration:length) ?? TrackToken.newVideo
        let a = next.freeTrack(.audio,start:t,duration:length) ?? TrackToken.newAudio
        let clips = makeClips(.marked(payload),at:t,videoTrack:v,audioTrack:a)
        guard !clips.isEmpty,clips.allSatisfy({ abs($0.sourceStart-payload.from) < 1e-6 &&
            abs($0.duration-length) < 1e-6 && $0.sourceStart+$0.duration <= payload.until+1e-6 }) else { throw MCPToolError("invalid_source_range") }
        next.clips += clips;next.materializeTokens()
        let ids = Set(clips.map(\.id))
        composeSourceCaptions(in:&next,ids:ids)
        let inserted = next.clips.filter { ids.contains($0.id) }
        guard inserted.count == clips.count,inserted.allSatisfy({ !next.isLocked($0.trackID) }) else { throw MCPToolError("locked_object") }
        return (next,inserted)
    }
}

/// The host limits capabilities based on explicit user verbs. The Skill chooses
/// one permitted action or asks a question. Success is based on the actual receipt.
struct StudioIntent {
    enum Action:String,CaseIterable {
        case append = "append_marked_source", gain = "adjust_gain", recognize = "recognize_captions"
        case translate = "translate_captions", revise = "revise_translation", style = "style_captions"
        case inspect = "inspect_timeline"
    }
    var permitted = [Action]()
    var targetLanguage:String?
    var bilingualDraft = false
    var gain:Double?
    var introduction = false
    var ordinal:Int?
    var small = false
    var original = false
    var update = false
    var offline = false
    var requiresAttachment = false
    var inlineTerms = ""
    var clarifyOnly = false
    var direct:Bool { permitted.count == 1 && !bilingualDraft && !clarifyOnly }

    func reference(_ attachment:InterviewAttachment?) -> CaptionReference {
        var reference = attachment?.reference ?? CaptionReference(inlineTerms)
        if attachment != nil, !inlineTerms.isEmpty {
            // The user's explicit glossary wins over automatically extracted terms.
            // Retain the local script, its timing anchors and service consent.
            var seen = Set<String>()
            let terms = CaptionReference(inlineTerms).terms + reference.terms
            reference.terms = Array(terms.filter { seen.insert($0.lowercased()).inserted }.prefix(120))
        }
        if offline { reference.service = .device; reference.allowTerms = false; reference.allowReview = false }
        return reference
    }

    init(_ input:String) {
        let p = input.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        func contains(_ values:[String]) -> Bool { values.contains(where:p.contains) }
        func matches(_ pattern:String) -> Bool { p.range(of:pattern,options:.regularExpression) != nil }
        let cut = contains(["压到","剪成","剪到","采访短版","组一版","剪个","缩到","剪出","粗剪","剪辑成","短视频","rough cut","cut to ","short cut"])
        let negated = matches(#"(?:不想|没让|先不|不必|不准|不需要|不用|不许|停止|不要|不能|请勿|别|取消|不)\s*(?:再|去|帮我|把[^\n，。；]{0,20}|直接)?\s*(?:降低|调低|提高|改动|修改|重新识别|生成|翻译|翻成|再译|转写|追加|放到|加入|加到|调大|调小|放大|缩小|识别|剪辑|剪|动手|调整|调节|执行|发送|上传)|(?:never|avoid|without|don't|don’t|do not|stop)\s+(?:add|append|turn|reduce|apply|edit|translat|chang|adjust|lower|rais|send|upload|recogniz|transcrib|cut)"#)
        let readOnly = negated || contains(["只读","只查","不改动","不做改动","只说明","只问","假如","假设","如果我","会怎样","会怎么样","什么效果","只预览","不修改","不改变","能不能","what if","just tell me","explain","只看","只查询","只找","只列","先别","先不","只分析","只定位","别动时间线","不要修改","不要执行","不要剪","不要改","仅查询","先预览","先看看","怎么看","怎么做","如何","能否","不要翻","不要识别","不执行","do not","don't","only find","just find","read only","without editing","how do","how to"])
        let search = contains(["找出","帮我找","原话","他说","搜一下","搜索","查一下","定位","find ","search ","locate "])
        let translation = contains(["翻译","翻成","译成","翻为","译为","译到","翻到","双语","英文轨","英语轨","中文轨","translate","bilingual","english subtitles","chinese subtitles"])
        let chinese = matches(#"(?:成|为|到|转|译|生成|加|出|做|一条)\s*(?:一条)?(?:中[文语]|汉语)|英译中|to (?:simplified )?chinese|chinese subtitles"#)
        let english = matches(#"(?:成|为|到|转|译|生成|加|出|做|一条)\s*(?:一条)?(?:英[文语])|中译英|to english|english subtitles"#)
        if english != chinese { targetLanguage = chinese ? "zh" : "en" }
        else if contains(["英文","英语","english"]) && !contains(["中文","汉语","chinese"]) { targetLanguage = "en" }
        else if contains(["中文","汉语","chinese"]) && !contains(["英文","英语","english"]) { targetLanguage = "zh" }
        small = contains(["小一号","缩小","小一点","smaller","小些"])
        original = contains(["原声","原轨","原语","original captions"])
        update = contains(["更新","补译","重译","重翻","refresh","update"])
        offline = contains(["离线","本机识别","本地识别","on-device","offline"])
        requiresAttachment = contains(["这份稿","这篇稿","参考稿","附件","attached","reference file"])
        if let r = p.range(of:#"(?:第\s*[零一二三四五六七八九十\d]+\s*[句条段]|(?:line|cue|paragraph)\s*\d+)"#,options:.regularExpression) {
            let raw = String(p[r].filter { $0.isNumber })
            ordinal = InterviewIntent.index(raw).map { $0+1 }
        }
        if contains(["目前有","现在有","有几条","多少条","多长","概览","检查时间线","列出字幕轨","几条字幕","总时长","how many","duration of","list tracks","timeline summary"]) && !search {
            permitted.append(.inspect)
        }
        if readOnly && !search && permitted.isEmpty && !InterviewIntent(input).queryOnly { clarifyOnly = true }
        guard !readOnly, !search || cut else { return }
        if cut { bilingualDraft = translation; return }
        if contains(["i/o","i、o","i 和 o","入出点","出入点","入点","出点","标记范围","刚选的素材","marked range","in/out","marked source"]) &&
            contains(["片尾","末尾","最后","结尾","尾部","追加","append","at the end","to the end"]) { permitted.append(.append) }
        if contains(["音量","增益","音频","声音","降低","调低","volume","gain","louder","quieter","db","分贝"]),
           let range = p.range(of:#"[-+−]?\s*[0-9]+(?:\.[0-9]+)?\s*(?:db|分贝)"#,options:.regularExpression),
           let n = Double(p[range].filter { $0.isNumber || ".-+".contains($0) }),abs(n) <= 60 {
            let down = n < 0 || p[range].contains("−") || contains(["降低","调低","减小","减少","减","压低","低","下调","调小","down","reduce","lower","quieter"])
            let up = p[range].contains("+") || contains(["提高","增加","加大","提升","调高","上调","turn up","increase","boost","raise","louder"])
            introduction = contains(["开头","第一个","片头","第一段","首段","intro","opening","first clip"])
            if down != up && n != 0 && !contains(["降到","调到","设为","设置为","set to"]) {
                gain = down ? -abs(n) : abs(n)
                permitted.append(.gain)
            }
        }
        if contains(["重新识别","识别字幕","混说识别","听写","转写","提取字幕","生成字幕","自动字幕","识别这","识别，","照稿识别","transcribe","recognize","generate captions"]) {
            permitted.append(.recognize)
            if let r = input.range(of:#"(?:术语|专名|专有名词|提示词|里面会说|热词|terms|names)\s*[：:]?\s*"#,options:[.regularExpression,.caseInsensitive]) {
                inlineTerms = String(input[r.upperBound...].prefix(300)).trimmingCharacters(in:CharacterSet(charactersIn:"。.!！ "))
                    .replacingOccurrences(of:" 和 ",with:"，")
            }
        }
        if contains(["口语","润色","改译","换个说法","改写","改得","更自然","rephrase","conversational","rewrite"]) &&
            (targetLanguage != nil || contains(["译文","译轨","translation"])) { permitted.append(.revise) }
        else if small || contains(["字号","字体大","大一号","bigger","larger"]) {
            if !translation || contains(["只改","现有","已有","原来的","已生成","existing"]) {
                if contains(["字幕","译轨","轨","caption","subtitle"]) { permitted.append(.style) }
            } else { permitted.append(.translate) }
        } else if translation { permitted.append(.translate) }
        if permitted.count > 1 || (permitted.isEmpty && contains(["db","分贝"])) { clarifyOnly = true }
    }
}

@MainActor
final class StudioTurn {
    let intent:StudioIntent
    let stamp:CutStamp
    let attachment:InterviewAttachment?
    let marked:SourcePlacement?
    let selection:Set<UUID>
    private let referenceClips:Set<UUID>
    let data:[String:Any]
    private(set) var action:StudioIntent.Action?
    private(set) var clarification:String?
    private(set) var read = false
    init(_ intent:StudioIntent,editor:EditorModel,attachment:InterviewAttachment?,references:[AgentReference] = []) throws {
        self.intent = intent
        self.stamp = editor.cutStamp
        self.attachment = attachment
        self.selection = editor.selection
        referenceClips = Set(references.compactMap { $0.clip?.id })
        if !references.isEmpty, !intent.permitted.contains(.inspect) {
            guard intent.permitted == [.gain], referenceClips.count == references.count, !intent.introduction else {
                throw MCPToolError(ui("这项操作需要明确选择时间线目标。请取消 @ 引用后再操作。","This action requires a timeline target. Clear @ references before continuing."))
            }
        }
        let p = editor.project
        var data:[String:Any] = ["allowed":intent.permitted.map(\.rawValue),"revision":stamp.revision,
                                  "seconds":p.duration,"audioTracks":p.audioTracks.count,"videoTracks":p.videoTracks.count,
                                  "captionTracks":p.captionTracks.map { ["kind":$0.role.rawValue,"language":$0.language ?? "original","locked":$0.locked] as [String:Any] }]
        if intent.permitted.contains(.append) {
            let x = try editor.explicitSource()
            marked = x
            data["sourceRangeSeconds"] = [x.from,x.until]
        } else { marked = nil }
        if intent.permitted.contains(.recognize) {
            if let attachment {
                guard attachment.current(stamp) else { throw MCPToolError(ui("参考文本已过期，请重新附加。","Reference expired. Attach it again.")) }
                data["reference"] = ["attached":true,"characters":attachment.reference.text.count]
            } else if intent.requiresAttachment {
                throw MCPToolError(ui("请用回形针附上参考文本，全文将留在本机。","Attach the reference script with the paperclip. It stays on this Mac."))
            }
        }
        if let delta = intent.gain { data["gainChangeDB"] = delta }
        if let n = intent.ordinal { data["ordinal"] = n }
        if let lang = intent.targetLanguage { data["language"] = lang }
        data["selectedClips"] = referenceClips.isEmpty ? selection.count : referenceClips.count
        data["targetIntro"] = intent.introduction
        self.data = data
    }
    static var tools:[[String:Any]] {
        [MCPTools.tool("get_context","Read request scope","Read allowed actions, target summary and source revision. No media or reference text.",readOnly:true),
         MCPTools.tool("choose_action","Select one action","Choose an action in get_context.allowed. This schedules validation, not a write.",
                       ["action":MCPTools.str("One allowed choice"),"revision":["type":"integer"]],required:["action","revision"]),
         MCPTools.tool("clarify","Clarify a target","Ask only about an ambiguous object. Do not claim any work was performed.",
                       ["question":MCPTools.str("One short question")],required:["question"])]
    }
    func select(_ name:String,args:[String:Any]) throws -> [String:Any] {
        if name == "get_context" { read = true;return data }
        guard read,action == nil,clarification == nil else { throw MCPToolError("invalid_action_state") }
        if name == "clarify",let sentence = args["question"] as? String,
           sentence.count <= 140, sentence.hasSuffix("?") || sentence.hasSuffix("？") {
            clarification = sentence;return ["accepted":true,"write":false]
        }
        guard name == "choose_action",let key = args["action"] as? String,let choice = StudioIntent.Action(rawValue:key),
              Set(args.keys) == ["action","revision"],args["revision"] as? Int == stamp.revision,
              intent.permitted.contains(choice) else { throw MCPToolError("invalid_action") }
        action = choice
        return ["accepted":true,"scheduled":key,"write":false]
    }
}

extension StudioTurn {
    private func audioIndices(_ m:EditorModel) throws -> [Int] {
        let p = m.project
        let audio = Set(p.audioTracks.filter(p.isAudible).map(\.id))
        let active = p.clips.indices.filter { p.clips[$0].kind == .audio && audio.contains(p.clips[$0].trackID) }
        let ids = p.linked(referenceClips.isEmpty ? selection : referenceClips)
        let result:[Int]
        if intent.introduction,let first = active.map({p.clips[$0].start}).min() {
            result = active.filter { abs(p.clips[$0].start - first) < 0.5 / p.fps }
            guard result.count == 1 else { throw MCPToolError(ui("片头有多条可听音频，请选中要改的那条。","Multiple clips play at the start. Select one audio clip.")) }
        } else {
            result = active.filter { ids.contains(p.clips[$0].id) }
        }
        guard !result.isEmpty else { throw MCPToolError(ui("请选择要调音量的片段。","Select the clip whose gain you want to change.")) }
        guard result.allSatisfy({ !p.isLocked(p.clips[$0].trackID) }) else { throw MCPToolError("locked_object") }
        return result
    }

    private func track(_ p:Project,translationOnly:Bool) throws -> CaptionTrack {
        let subset = p.captionTracks.filter { track in
            if translationOnly && track.role != .translation { return false }
            if intent.original { return track.role == .original }
            return intent.targetLanguage == nil || track.language == intent.targetLanguage
        }
        guard subset.count == 1, let track = subset.first else {
            throw MCPToolError(ui("请明确要修改哪条字幕轨。","Specify one subtitle track to change."))
        }
        guard !track.locked else { throw MCPToolError("locked_object") }
        return track
    }

    private func paragraph(_ n:Int,editor m:EditorModel,track:CaptionTrack) throws -> (Set<String>,String) {
        guard n > 0, let original = m.project.captions else { throw MCPToolError("invalid_paragraph") }
        let words = m.contentDocument(nil).words
        let picked = words.filter { $0.paragraph == (words.first?.paragraph ?? 0)+n-1 }
        guard let lo = picked.first?.start, let hi = picked.last?.end else {
            throw MCPToolError(ui("当前文稿没有第 \(n) 段。","No paragraph \(n) in this transcript."))
        }
        let rows = m.blocks(on:original.id).filter { $0.start >= lo-0.002 && $0.start < hi-0.002 }
        let ids = Set(rows.map(\.id))
        let translated = m.blocks(on:track.id).filter { $0.start >= lo-0.002 && $0.start < hi-0.002 }
        guard !ids.isEmpty,!translated.isEmpty else { throw MCPToolError("missing_translation") }
        let refs = Set(rows.compactMap { row in row.cueKey.map { row.clipID.uuidString+"/"+$0 } })
        for clip in m.project.clips {
            for cue in clip.captionDubs?[track.id] ?? [] {
                let keys = Set((cue.references ?? []).map { clip.id.uuidString+"/"+$0 })
                if !keys.isDisjoint(with:refs) && (!keys.isSubset(of:refs) || cue.edited == true || cue.manualBreak == true) {
                    throw MCPToolError(ui("这一段包含手改或跨段译文，请先明确要替换的句子。","This paragraph includes manual or shared translations. Specify the exact cue."))
                }
            }
        }
        return (ids,translated.map(\.text).joined(separator:" "))
    }

    func execute(on m:EditorModel,prompt:String,connected:@escaping ()->Bool) async throws -> (CutReceipt?,String) {
        guard connected(),m.cutStamp == stamp,!Task.isCancelled else { throw CancellationError() }
        if let clarification { return (nil,clarification) }
        guard let action else { throw MCPToolError(ui("未收到可核验的操作，时间线保持不变。","No verifiable action. Timeline unchanged.")) }
        let request = CutRequest.local(action.rawValue,CutHash.text(prompt+"|"+(attachment?.id.uuidString ?? "")))
        var next = m.project
        switch action {
        case .inspect:
            let seconds = String(format:"%.1f",next.duration)
            let tracks = next.captionTracks.map(\.name).joined(separator:ui("、",", "))
            return (nil,ui("时长 \(seconds) 秒 · \(next.videoTracks.count) 条视频轨，\(next.audioTracks.count) 条音轨，\(next.captionTracks.count) 条字幕轨。",
                "\(seconds)s · \(next.videoTracks.count) video, \(next.audioTracks.count) audio, \(next.captionTracks.count) caption tracks.") + (tracks.isEmpty ? "" : " "+tracks))
        case .gain:
            guard let delta = intent.gain, m.selection == selection else { throw MCPToolError("stale_selection") }
            let indices = try audioIndices(m)
            var changed = [String]()
            for i in indices {
                let before = next.clips[i].gainDB
                guard (-60...12).contains(before+delta) else { throw MCPToolError(ui("会超过可用音量范围，未作修改。","Gain would be out of range. No change.")) }
                next.clips[i].gainDB += delta
                changed.append(String(format:"%.1f → %.1f dB",before,before+delta))
            }
            let receipt = try await m.commitAgentEdit(next,stamp:stamp,request:request,connected:{ connected() && m.selection == self.selection })
            guard indices.allSatisfy({ m.project.clip(next.clips[$0].id)?.gainDB == next.clips[$0].gainDB }) else { throw MCPToolError("gain_readback_failed") }
            return (receipt,ui("已调整 \(indices.count) 个音频片段","Adjusted \(indices.count) audio clips")+" · "+changed.prefix(3).joined(separator:" / "))
        case .append:
            guard let marked, try m.explicitSource() == marked,let name = m.project.asset(marked.id)?.name else { throw MCPToolError("stale_marks") }
            let (output,clips) = try m.stagingSource(marked,at:next.duration)
            let receipt = try await m.commitAgentEdit(output,stamp:stamp,request:request,connected:{ connected() && (try? m.explicitSource()) == marked })
            guard clips.allSatisfy({m.project.clip($0.id) == $0}) else { throw MCPToolError("source_readback_failed") }
            let amount = marked.length(next.fps),frames = Int((amount*next.fps).rounded())
            let range = String(format:"%.3f – %.3f s",marked.from,marked.until)
            return (receipt,ui("已追加到「\(m.timelineTitle)」末尾 · \(frames) 帧","Appended to \(m.timelineTitle) · \(frames) frames")+"\n"+name+" · "+range)
        case .recognize:
            let reference = intent.reference(attachment)
            let receipt = try await m.performRecognition(targets:next.mixTargets,retry:true,reference:reference,agent:request,connected:connected)
            return (receipt,m.captionRecognitionMessage)
        case .translate,.revise:
            let t = action == .revise || intent.update ? try track(next,translationOnly:true) : nil
            guard let language = intent.targetLanguage ?? t?.language else {
                throw MCPToolError(ui("要生成英语轨还是中文轨？","Create English or Chinese captions?"))
            }
            var only:Set<String>?, was = ""
            let index = intent.ordinal
            if action == .revise,let t {
                guard let index else { throw MCPToolError(ui("请指定文稿中的第几段。","Specify a transcript paragraph.")) }
                (only,was) = try paragraph(index,editor:m,track:t)
            }
            let receipt = try await m.translation.perform(m,language:language,updating:t?.id,only:only,rephrase:action == .revise,agent:request,connected:connected)
            if let t,let index,!was.isEmpty {
                let (_,after) = try paragraph(index,editor:m,track:t)
                return (receipt,ui("只调整了第 \(index) 段译文","Updated only paragraph \(index)")+"\n"+was+"\n→ "+after)
            }
            return (receipt,m.translation.message)
        case .style:
            let t = try track(next,translationOnly:false)
            let size = max(12,min(180,(t.style.size * (intent.small ? 0.9 : 1.1)).rounded()))
            guard t.style.size != size else { throw MCPToolError(ui("字号已到边界。","Font size at limit.")) }
            next.editTrack(t.id) { $0.style.size = size }
            let receipt = try await m.commitAgentEdit(next,stamp:stamp,request:request,connected:connected)
            guard m.project.captionTrack(t.id)?.style.size == size else { throw MCPToolError("style_readback_failed") }
            m.selectCaptionTrack(t.id)
            return (receipt,t.name+" · "+ui("字号","Size")+String(format:" %.0f → %.0f",t.style.size,size))
        }
    }
}
