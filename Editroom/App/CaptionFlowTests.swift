import AppKit

extension SelfTest {
    @MainActor static func checkCaptionFlow() throws {
        func spoken(_ text:String) -> [Transcript.Word] {
            text.enumerated().map { i,c in .init(start:Double(i)/5,end:Double(i+1)/5,text:String(c)) }
        }
        func fixture(_ parts:[String]) -> Project {
            var p = Project()
            p.captions = CaptionTrack()
            var t = 0.0
            for text in parts {
                let duration = Double(text.count)/5
                let a = MediaAsset(path:"/offline/\(UUID()).mov",name:"speech",kind:.video,duration:duration,width:1920,height:1080,fps:30,hasAudio:true)
                p.assets.append(a)
                let sheet = SourceCaptions.make(spoken(text),partial:false,preserving:nil)
                var c = Clip(trackID:p.audioTracks[0].id,kind:.audio,assetID:a.id,start:t,duration:duration)
                _ = sheet.bind(to:&c,fps:p.fps)
                p.clips.append(c)
                t += duration
            }
            return p
        }
        func display(_ p:Project) -> [CaptionBlock] { CaptionLayout.blocks(p) { _ in nil } }
        let rendered = ["我觉得","这次","可以","帮我","节省","时间"]
        let line = NSAttributedString(string:rendered.joined(),attributes:[.font:NSFont.systemFont(ofSize:40)])
        let breakIndex = CaptionRenderer.balancedSeam(rendered,line:line,width:380)
        try verifyStudio(breakIndex != nil && breakIndex != 3,"two visual lines avoid 可以|帮我")
        try verifyStudio(!CaptionLanguage.safeSeams(["体验","豆包","工作","很好"],terms:["豆包工作"]).contains(2),
                         "reference name protected in review")
        try verifyStudio(CaptionLanguage.Joint(spoken("没事咱这个日程"),3).depends,"spoken pronoun stays with subject")
        var review = fixture(["这款智能工具可以帮我节省很多时间"])
        let tooShort = SpeechCue(words:spoken("这个工具可以帮我节省很多时间"),suppressPunctuation:true)
        try verifyStudio(CaptionReview.choices(tooShort,moving:7).isEmpty,"keep local split when safe alternative is under 820ms")
        let tokens = spoken("这款智能工具可以帮我节省很多时间")
        let pair = [SpeechCue(words:Array(tokens.prefix(9)),suppressPunctuation:true),
                    SpeechCue(words:Array(tokens.dropFirst(9)),suppressPunctuation:true)]
        review.clips[0].captionSheet = pair
        let target:Set<UUID> = [review.clips[0].id]
        let options = CaptionReview.windows(review,targets:target)
        guard let item = options.first, item.next != nil, let pos = item.choices.first else { throw MCPToolError("missing joint review") }
        let changes = try CaptionReview.validated([["id":item.cue.id,"after":pos,"mark":""]],windows:options,project:review)
        let revised = changes.clips[0].captionSheet ?? []
        try verifyStudio(revised.map(\.id) == pair.map(\.id) && revised.flatMap(\.words) == tokens &&
                         revised.first?.words.count == pos,"joint review moves only the boundary")
        review.clips[0].captionSheet?[1].manualBreak = true
        try verifyStudio(CaptionReview.windows(review,targets:target).isEmpty,"manual seam never submitted")
        // Independent clips ensure no artificial recurring glossary entry is
        // inferred from a single phrase repeated eight times in one take.
        var many = fixture(Array(repeating:"这款智能工具可以帮我节省很多时间",count:8))
        for i in many.clips.indices {
            many.clips[i].captionSheet = pair.map { item in
                var copy = item
                copy.id = UUID().uuidString
                return copy
            }
        }
        let budgeted = CaptionReview.windows(many,targets:Set(many.clips.map(\.id)))
        try verifyStudio(budgeted.map(\.clip) == Array(0..<6) && budgeted.allSatisfy { $0.index == 0 && $0.next != nil },
                         "12 excerpts maximum across pairs, no overlapping review")
        try verifyStudio(CaptionLanguage.Joint(spoken("那也要去查表"),3).continuation,"modal stays with the following action")
        let brief = fixture(["我觉得","窦包工作","很好用"])
        try verifyStudio(display(brief).map(\.text) == ["我觉得窦包工作很好用"],"T06 automatic terminal punctuation is not a cut")
        var fixed = brief
        fixed.clips[0].captionSheet?[0].breakAfter = true
        try verifyStudio(display(fixed).first?.text == "我觉得","manual break wins")
        var other = brief
        other.clips[0].captionSheet?[0].words[2].speaker = "a"
        other.clips[1].captionSheet?[0].words[0].speaker = "b"
        try verifyStudio(display(other).first?.text == "我觉得","speaker change preserved")
        let model = EditorModel(slot:UUID().uuidString,background:true)
        defer { model.forgetSlot() }
        for (parts,bad) in [
            (["这个工具可以直接检测你电脑","里安装了哪些工具"],"电脑|里"),
            (["我觉得豆包工作确实帮我节省了很多","时间"],"很多|时间"),
            (["这个系统现在可以自动帮我们把","所有的工作都安排得非常好"],"把|所有")
        ] {
            var p = fixture(parts)
            let take = p.clips.map(\.captionTake)
            model.refreshPlacedCaptions(in:&p,prior:Project())
            let rows = display(p)
            let shown = rows.map(\.text).joined(separator:"|")
            try verifyStudio(!shown.contains(bad) && rows.map(\.text).joined() == parts.joined() &&
                rows.allSatisfy { $0.text.count > 2 } && Set(rows.map(\.id)).count == rows.count &&
                p.clips.map(\.captionTake) == take,"reflow without changing audio anchors \(shown)")
        }
        for (text,bad) in [("我们可以根据自己的任务难度去选择不同的模型","任务|难度"),
                           ("我们目前的工作在日常使用当中是比较简洁的","日常|使用"),
                           ("如果是这样的话就是可不可以请您表达一下大概的意思","请|您"),
                           ("很多人对于这个产品仍然有一些顾虑所以今天我们一起来看看","仍然|有"),
                           ("我觉得这个功能最大的好处是可以帮我节省很多时间","帮|我"),
                           ("在我的日常使用感受来说这些偏专业的一些工作任务他也能够很好的理解的","偏|专业")] {
            let rows = SpeechSegmentation.make(spoken(text),reference:CaptionReference(),style:CaptionStyle(),size:CGSize(width:1920,height:1080))
            let shown = rows.map(\.shown).joined(separator:"|")
            try verifyStudio(!shown.contains(bad) && rows.map(\.shown).joined() == text && rows.count > 1,"offline \(shown)")
        }
    }
}
