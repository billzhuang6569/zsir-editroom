import Foundation

extension SelfTest {
    static func verifyLocalSpelling(_ base:Project,dir:URL) async throws {
        // A recognizer can split Chinese into single characters and group
        // letters from two adjacent product names into a single token.
        let reference = CaptionReference("豆包工作、飞书妙记、ACoS、TACoS、Prompt")
        let text = "可以考虑一下自己的使用场景以及兜包工作它本身的优势"
        let segments:[Transcript.Word] = text.enumerated().map { i,c in
            .init(start:Double(i)*0.18,end:Double(i+1)*0.18,text:String(c))
        }
        let sample = SpeechSegmentation.make(segments,reference:reference,style:CaptionStyle(),size:CGSize(width:1920,height:1080))
        try verifyStudio(sample.contains(where:{$0.shown.contains("兜包工作")}) && sample.map(\.shown).joined()==text,
                         "probable names stay in a single cue without rewriting ASR")
        let evidence = reference.prepare([.init(start:0,end:1.2,text:"AcosTAcos。")])
        try verifyStudio(evidence.count == 1 && evidence.first?.text == "ACoS TACoS。" && evidence.first?.end == 1.2,
                         "unambiguous adjacent glossary spellings share the original source anchor")
        let spelling = "豆包工作".enumerated().map { i,c in
            Transcript.Word(start:Double(i)*0.2,end:Double(i+1)*0.2,text:String(c),identityUs:Int64(200_000*i),speaker:"v")
        }
        let prepared = reference.prepare(spelling)
        try verifyStudio(prepared.map(\.identityUs) == spelling.map(\.identityUs) &&
                         prepared.map(\.start) == spelling.map(\.start) && prepared.map(\.end) == spelling.map(\.end),
                         "a matched Mandarin term keeps its original selectable word times")
        let hesitation:[Transcript.Word] = [.init(start:0.2,end:0.5,text:"我们在",speaker:"A"),
            .init(start:1.43,end:1.8,text:"准备",speaker:"A"),.init(start:1.8,end:2.4,text:"采访。",speaker:"A")]
        try verifyStudio(CaptionReference().prepare(hesitation).map(\.text).joined() == "我们在准备采访。",
                         "a breath after a preposition does not manufacture a full stop")
        let multiPart:[Transcript.Word] = [.init(start:0,end:1.1,text:"先看介绍吗？",speaker:"A"),
            .init(start:1.14,end:2.6,text:"还是先看演示？",speaker:"A"),.init(start:2.61,end:3.4,text:"先看演示。",speaker:"B")]
        let questions = try EditorModel.stageMix(multiPart,targets:base.mixTargets,retry:true,reference:CaptionReference(),
                                                   base:base,prior:base.captionRevision{_ in nil}).0
        let questionWords = ContentDocument(questions,assetID:nil){_ in nil}.words
        try verifyStudio(questionWords.map(\.paragraph) == [0,0,1],
                         "one speaker's two-part question stays together before a different speaker answers")
        let recurring = "我们试试豆包工作。这是豆包工作的优势。听说豆包工作能帮忙。大家平时在公司里有哪些是豆包工作能够处理的，哪些不能？"
        let repeated = recurring.enumerated().map { i,c in
            Transcript.Word(start:Double(i)*0.15,end:Double(i+1)*0.15,text:String(c))
        }
        let rows = SpeechSegmentation.make(repeated,reference:CaptionReference(),style:CaptionStyle(),size:CGSize(width:1920,height:1080))
        try verifyStudio(rows.reduce(0) { $0 + $1.shown.components(separatedBy:"豆包工作").count-1 } == 4 &&
                         rows.map(\.shown).joined() == CaptionLanguage.screen(recurring),
                         "a recurring name stays intact without a supplied glossary or word replacement")
        let bilingual = ["这次","我们","按照","一个","before","and","after","对比","来说明。"]
        let spoken = bilingual.enumerated().map { i,s in
            Transcript.Word(start:Double(i)*0.4,end:Double(i+1)*0.4,text:s)
        }
        let phrases = SpeechSegmentation.make(spoken,reference:CaptionReference(),style:CaptionStyle(),size:CGSize(width:1920,height:1080))
        try verifyStudio(phrases.contains(where:{$0.shown.contains("before and after")}),
                         "short coordinated English phrase in Mandarin stays in one caption")
        var terms = CaptionTermIndex(reference.terms)
        try verifyStudio(terms.spelling(in:"向你推荐多包工作") == "向你推荐豆包工作" &&
                         terms.spelling(in:"非书庙吉") == "飞书妙记" &&
                         terms.spelling(in:"非常重要的工作") == nil &&
                         terms.spelling(in:"没有豆包工作") == nil && terms.spelling(in:"今年增长35%") == nil,
                         "constrained phonetic matching proposes names only for review")
        var ambiguous = CaptionTermIndex(["林晓文","林筱文"])
        try verifyStudio(ambiguous.spelling(in:"请林小文回答") == nil,
                         "ambiguous Mandarin name is never suggested")
        let prose = CaptionReference("This is an ordinary sentence.")
        try verifyStudio(prose.isScript && !prose.terms.contains(prose.text),"plain English prose does not become a single cloud hint")
        let manuscript = CaptionReference("你会怎么推荐豆包工作这款工具呢？希望使用豆包工作的人，可以考虑豆包工作本身的优势。哪些是豆包工作能够处理的？")
        try verifyStudio(manuscript.isScript && manuscript.terms.contains("豆包工作") &&
                         !manuscript.terms.contains(where:{$0.contains("如何使用") || $0.contains("可以考虑")}),
                         "recurring unquoted brand inferred from distinct manuscript contexts")
        let m = EditorModel(slot:UUID().uuidString,background:true)
        defer { m.forgetSlot() }
        let continuous = "采访的时候我们还在录吗在录着这段对话的例子能够更好地去用到我们的工作当中"
        let turn = continuous.enumerated().map { i,c in
            Transcript.Word(start:Double(i)*0.18,end:Double(i+1)*0.18,text:String(c))
        }
        let dialogue = try EditorModel.stageMix(turn,targets:base.mixTargets,retry:true,reference:CaptionReference(),
                                                 base:base,prior:base.captionRevision{_ in nil}).0
        let reading = ContentDocument(dialogue,assetID:nil){_ in nil}
        let paragraphs = Dictionary(grouping:reading.words,by:\.paragraph)
        let timeline = CaptionLayout.blocks(dialogue){ _ in nil }
        try verifyStudio(paragraphs[0]?.last?.text.hasSuffix("吗？") == true && paragraphs[1]?.first?.text == "在" &&
                         reading.text(reading.whole).contains("用到我们的") &&
                         timeline.map(\.text).joined() == continuous,
                         "spoken question and answer separate in Content, phrases and on-screen words stay intact")
        let heardName = try EditorModel.stageMix([.init(start:0,end:1.5,text:"非书庙吉")],targets:base.mixTargets,retry:true,reference:reference,base:base,prior:base.captionRevision{_ in nil}).0
        m.mutate { $0 = heardName }
        m.referenceDifferences = reference.comparisons(in:heardName,targets:base.mixTargets)
        guard let flagged = m.pendingCaptionDifferences.first,flagged.origin == .meaning else { throw MCPToolError("missing negation review") }
        m.resolveCaptionDifference(flagged,accept:true)
        try verifyStudio(m.project == heardName,"a name resembling a negation cannot replace the original in one click")
        m.referenceDifferences = []
        let glossary = CaptionReference("Prompt、林晓文、SkillHub")
        let figures = CaptionReference("我们今年增长35%以后再看下一年。")
        let words:[Transcript.Word] = [
            .init(start:0.2,end:1.8,text:"使用 promt 做剪辑。"),
            .init(start:3.5,end:5.3,text:"今天请林小文参加。"),
            .init(start:7,end:10,text:"我们今年增长3.5%以后再看下一年。"),
            .init(start:12,end:13.4,text:"不能删除！")]
        let p = try EditorModel.stageMix(words,targets:base.mixTargets,retry:true,reference:glossary,base:base,
                                          prior:base.captionRevision{_ in nil}).0
        m.mutate { $0 = p }
        let proposed = glossary.comparisons(in:p,targets:base.mixTargets)
        let conflict = figures.comparisons(in:p,targets:base.mixTargets)
        try verifyStudio(proposed.count == 2 && proposed[0].suggestion.suggested.first?.shown.contains("Prompt") == true &&
                         proposed[1].suggestion.suggested.first?.shown.contains("林晓文") == true &&
                         conflict.count == 1 && conflict.first?.origin == .number &&
                         m.captionBlocks[0].text.contains("promt") && m.captionBlocks[2].text.contains("3.5%"),
                         "near spelling, Mandarin homophone and conflicting number stay review-only")
        m.referenceDifferences = proposed+conflict
        try verifyStudio(m.pendingCaptionDifferences.count == 3,"in-memory comparison linked to source occurrences")
        if CommandLine.arguments.contains("--ui46") {
            m.inspectorSection = .captions
            m.inspectedCaptionDifference = proposed[0].id
            try await studioSnapshot(InspectorView(model:m),width:348,height:620,url:dir.appendingPathComponent("term-check.jpg"))
            m.inspectedCaptionDifference = nil
        }
        let copy = dir.appendingPathComponent("unapproved.room")
        m.saveForTest(to:copy)
        let saved = try String(contentsOf:copy,encoding:.utf8)
        try verifyStudio(!saved.contains("林晓文") && !saved.contains("Prompt") && !saved.contains("35%以后"),"reference alternatives not serialized")
        m.resolveCaptionDifference(conflict[0],accept:true)
        try verifyStudio(m.project == p && m.pendingCaptionDifferences.count == 3,"no one-click number replacement")
        m.resolveCaptionDifference(proposed[0],accept:true)
        let doc = m.contentDocument(nil)
        try verifyStudio(m.captionBlocks[0].text.contains("Prompt") && doc.text(doc.whole).contains("Prompt") &&
                         m.project.captionedClips.first?.captionTake == p.captionedClips.first?.captionTake &&
                         m.pendingCaptionDifferences.count == 2,"single spelling approval updates manuscript, raw take unchanged")
        m.undo()
        try verifyStudio(m.project == p,"spelling acceptance undo")
        let second = m.captionBlocks[1]
        m.setCaptionText(second,to:"只保留手动校对")
        let manual = m.project
        m.resolveCaptionDifference(proposed[1],accept:true)
        try verifyStudio(m.project == manual && m.pendingCaptionDifferences == conflict,"stale glossary cannot overwrite a later correction")
        let duplicate = CaptionReference(figures.text+figures.text)
        try verifyStudio(duplicate.comparisons(in:p,targets:base.mixTargets).isEmpty,"repeated script anchor cannot authorize a number match")
        // Reproduced from an on-device Chinese/English speech pass. The
        // transcriber joined the title and dropped two initial consonants.
        let title = CaptionReference("Final Cut Pro")
        let plain = ["我们用","Finalutro","剪辑采访","只","有","成","本","下","降","才","可能","增长","3.5%"]
        let times = [0.0,0.42,1.74,2.70,3.12,3.24,3.48,3.60,3.84,4.02,4.5,4.8,5.16,6.30]
        let phrase = plain.indices.map { Transcript.Word(start:times[$0],end:times[$0+1],text:plain[$0]) }
        let cut = SpeechSegmentation.make(phrase,reference:title,style:CaptionStyle(),size:CGSize(width:1920,height:1080))
        try verifyStudio(cut.count == 2 && cut[0].shown.hasSuffix("剪辑采访") &&
                         cut[1].shown.hasPrefix("只有成本下降才可能增长") && cut[1].shown.contains("3.5%"),
                         "a short condition and consequence fit together without an ASR pause")
        let speech:[Transcript.Word] = [
            .init(start:0,end:0.42,text:"我们用"),
            .init(start:0.42,end:1.74,text:"Finalutro"),
            .init(start:1.74,end:2.70,text:"剪辑采访"),
            .init(start:3.12,end:6.50,text:"只有成本下降才可能增长3.5%")
        ]
        let mixed = try EditorModel.stageMix(speech,targets:base.mixTargets,retry:true,reference:title,base:base,
                                            prior:base.captionRevision{_ in nil}).0
        let matches = title.comparisons(in:mixed,targets:base.mixTargets)
        try verifyStudio(matches.count == 1 && matches[0].origin == .term &&
                         matches[0].original.first?.shown.contains("Finalutro") == true &&
                         matches[0].suggestion.suggested.first?.shown.contains("Final Cut Pro") == true &&
                         mixed.captionedClips.flatMap({$0.captionSheet ?? []}).contains(where:{$0.shown.contains("3.5%")}),
                         "joined multiword name is a review suggestion, preserving the spoken number")
        for words in ["Final Cut Pro、Final But Pro", "Final Cut Pro 2", "Finalutro、Final Cut Pro", "Cut Pro"] {
            try verifyStudio(CaptionReference(words).comparisons(in:mixed,targets:base.mixTargets).isEmpty,
                             "ambiguous, exact or partial glossary cannot propose a replacement")
        }
        let script = CaptionReference("我们用 Final Cut Pro 剪辑采访。")
        try verifyStudio(script.comparisons(in:mixed,targets:base.mixTargets).first?.suggestion == matches[0].suggestion,
                         "a script and a term list identify the same joined product name")
        // Optional speech fixture. Run only with the synthetic mixed-language
        // recording, not with the user's open project or a remote recognizer.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of:"--mixed46"),args.indices.contains(i+1) {
            guard case .heard(let heard) = await Transcripts.transcribe(URL(fileURLWithPath:args[i+1])),
                  !heard.words.isEmpty else { throw MCPToolError("No mixed-language speech") }
            let local = try EditorModel.stageMix(heard.words,targets:base.mixTargets,retry:true,reference:title,base:base,
                                                prior:base.captionRevision{_ in nil}).0
            let owner = EditorModel(slot:UUID().uuidString,background:true)
            defer { owner.forgetSlot() }
            owner.mutate { $0 = local }
            let original = owner.captionBlocks.map(\.text).joined()
            owner.referenceDifferences = title.comparisons(in:local,targets:base.mixTargets)
            if !original.contains("Final Cut Pro") {
                guard let found = owner.pendingCaptionDifferences.first,found.origin == .term else {
                    throw MCPToolError("Missing mixed-language product name proposal")
                }
                owner.inspectorSection = .captions
                owner.inspectedCaptionDifference = found.id
                try await studioSnapshot(InspectorView(model:owner),width:384,height:630,url:dir.appendingPathComponent("mixed-term.jpg"))
                try verifyStudio(owner.project == local,"real mixed speech review leaves audio and project untouched")
                owner.resolveCaptionDifference(found,accept:true)
            }
            let corrected = owner.captionBlocks.map(\.text).joined()
            let doc = owner.contentDocument(nil)
            try verifyStudio(owner.captionBlocks.contains(where:{ $0.text.hasPrefix("只有成本下降") && $0.text.contains("3.5%") }),
                             "short paired condition preserved in mixed audio")
            try verifyStudio(corrected.contains("Final Cut Pro") && corrected.contains("3.5%") &&
                             doc.text(doc.whole).contains("Final Cut Pro") &&
                             owner.project.captionedClips.first?.captionTake == local.captionedClips.first?.captionTake,
                             "real mixed speech retains numeric value, manuscript and original take")
        }
        if CommandLine.arguments.contains("--ui46") {
            m.referenceDifferences = conflict
            m.inspectorSection = .captions
            m.inspectedCaptionDifference = conflict[0].id
            try await studioSnapshot(InspectorView(model:m),width:384,height:640,url:dir.appendingPathComponent("comparison.jpg"))
        }
    }
}
