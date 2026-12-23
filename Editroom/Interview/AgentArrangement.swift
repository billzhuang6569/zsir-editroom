import Foundation

/// Parse only the host-side placement constraints. Codex chooses the narrative
/// order, and cannot choose a time, add IDs, or confirm the resulting edit.
struct AgentArrangement {
    let at:Double?
    let breaths:Bool

    init(at:Double,breaths:Bool) { self.at = at; self.breaths = breaths }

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

struct AgentPlacementRecord {
    let id:String
    let start:Double
    let length:Double
    let ripple:Bool
    let order:[UUID]
    let source:AgentBoard
    var stamp:CutStamp
}

struct PendingArrangement {
    let id = UUID()
    let original:AgentBoard
    let prepared:AgentBoard
    let prior:AgentPlacementRecord?
    let stamp:CutStamp
    let edit:ContentEdit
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
