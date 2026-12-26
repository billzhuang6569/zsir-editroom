import Foundation
import NaturalLanguage
import AppKit

enum CaptionLanguage {
    static func chinese(_ value:String) -> Bool {
        value.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) || (0x20000...0x2FA1F).contains($0.value) }
    }

    /// Hide only decorative marks. Keep meaningful characters in names, quantities,
    /// times, addresses, abbreviations, version numbers and signed measurements.
    static func isDecoration(_ chars:[Character], _ i:Int) -> Bool {
        let c = chars[i]
        guard "，。！？、；：…—“”‘’（）【】《》〈〉「」『』﹏,.!?;:\"'()[]{}<>".contains(c) else { return false }
        if i > 0 && i+1 < chars.count {
            let a = chars[i-1], b = chars[i+1]
            if ".,:，：".contains(c) && a.isNumber && b.isNumber { return false }
            if ".'?:".contains(c) && (a.isASCII && (a.isNumber || a.isLetter)) &&
                (b.isASCII && (b.isNumber || b.isLetter || b == "/")) { return false }
        }
        if c == "." && i >= 3 && chars[i-2] == "." && chars[i-1].isLetter && chars[i-1].isASCII { return false }
        return true
    }
    static func screen(_ value:String) -> String {
        let a = Array(value)
        var result = ""
        for i in a.indices where !isDecoration(a,i) { result.append(a[i]) }
        return result.trimmingCharacters(in:.whitespacesAndNewlines)
    }
    static func meaning(_ value:String) -> String {
        String(screen(value).filter { !$0.isWhitespace }).lowercased()
    }
    /// Most Mandarin recognizers emit one character per token. Inspect the
    /// phrase on BOTH sides, including a classifier split across two tokens.
    /// A sentence-final 的 or the first 过 of 过去 is not by itself an error.
    struct Joint {
        let depends:Bool
        let weak:Bool
        let launch:Bool
        let transition:Bool
        let answer:Bool
        let question:Bool
        let classifier:Bool
        let unfinished:Bool
        let predicateStart:Bool
        let phraseStart:Bool
        let continuation:Bool
        init(_ words:[Transcript.Word],_ at:Int) {
            let left = CaptionLanguage.screen(words[max(0,at-5)..<at].map(\.text).joined())
            let right = CaptionLanguage.screen(words[at..<min(at+4,words.count)].map(\.text).joined())
            // A discourse marker is usually the start of a thought. In contrast
            // a modal, conjunction or polite request should travel with its object.
            phraseStart = ["比如","其实","也就是","以及","包括","对于","如果","也可以","去做","就说","咱们","咱这","那我们","就我们",
                           "或者说","是不是","会不会","有哪些","哪些是","在日常","另外","那像","对大多数","然后",
                           "那就","那也要","就是","的确","这次","那我","去搭建","有大量","在我的","就可以","在工作","去选择","有很多"].contains(where:right.hasPrefix)
            continuation = (left.hasSuffix("要") && ["去","把","让","做","给","用"].contains(where:right.hasPrefix)) ||
                ["可能","应该","已经","不够","或者说","大多数","大部分","对于","按照","还在","很多","更好","更偏",
                            "根据","使用了","加入了","所有","需要","非常","这是","特别","是否","是不是","会不会","越来越",
                            "相对","日常","仍然","依然","哪些","想要","可以","其实","如果","例如","相比","主要","偏向于","大概","适配了"].contains(where:left.hasSuffix) ||
                (left.last.map { "和或请更把将还偏仍在跟与及而那也".contains($0) } == true ||
                 (left.hasSuffix("会") && !["机会","社会","会议","体会","开会","大会","学会"].contains(where:left.hasSuffix))) ||
                ["来说","而言","的话","方面","一点","一些的","当中","之间","以后","之后","之前"].contains(where:right.hasPrefix)
            // Keep a verb with its short object and an adverb with its adjective.
            predicateStart = ["好处是","原因是","问题是","关键是","优势是","意思是","结果是"].contains(where:left.hasSuffix) ||
                (["可以","能够","需要","会让","确实","特别","偏向","非常","我","你","您","他","她","帮我们","帮你们"].contains(where:right.hasPrefix) &&
                 !["不","没","也","就","都","很","还","才","的"].contains(where:left.hasSuffix))
            let open = ["还在","正在","这些","那些","这个","那个","每个","每一","包括","这么","那么","一些","一样的","比如","例如","关于",
                        "一种","一位","一件","一条","一个","几个","一项","两种","这一","那一","非常","主要是","没有","需要把","不能","不要","为了"]
            let classifiers = ["这种","那种","各个","对于","的问题是","它的","我们的","他们的","我的","你的","自己的"]
            let closers = ["们","的","了","吗","呢","嘛","着","一下","上面","上的","里的","掉","里安装","里边","里面","当中","之前的","以后再"]
            let modifiers = ["比较","特别","更加","有些","其中的","很多","一个很","之所以","因为","如果","但是","只有","只要","除非"]
            transition = ["首先","其次","另外","最后","那其次","那其实","那我们","那像","不过","所以说","也就是说","比如说","那接下","并且","与此同时","我认为","然后呢","换句话说"].contains(where:right.hasPrefix)
            launch = transition || ["如果","只有","只要","除非","但是","所以","因为","然后","那么","比如","例如","而且","我们","还是","其实","这个时候","也可以","他就","同时","这样","包括","以及","有哪些","哪些","它本身","他们","现在呢"].contains(where:right.hasPrefix)
            classifier = left.last.map { "一两二三四五六七八九十每哪几这那".contains($0) || $0.isNumber } == true &&
                right.first.map { "个位种条项套句段点次家块份本件名台天年月分钟".contains($0) } == true
            question = ["吗","对吧","是吧","好不好","行不行","对不对","是不是"].contains(where:left.hasSuffix)
            answer = ["是的","没错","对的","对啊","我认为","我觉得","当然","可以的","好呀","确实","在录","没有问题"].contains(where:right.hasPrefix)
            // A hesitation after a conjunction is part of the next phrase.
            let stem = String(left.reversed().drop(while:{ "啊呃嗯呢".contains($0) }).reversed())
            unfinished = ["以及","并且","或者","还有","对于","因为","所以","如果","它其实","自己去","属于","它有","就是","我们的","一个","一些","使用","看起来","很多的","方便","更多偏"].contains(where:stem.hasSuffix) ||
                stem.last.map({ "在跟把给向与被及从让持像很帮偏替将".contains($0) }) == true
            let pronoun = ["我们","你们","他们","它们","这个","这些","他","我","你","它","您","她","咱","咱们"].contains(where:left.hasSuffix)
            depends = classifier || open.contains(where:left.hasSuffix) || classifiers.contains(where:left.hasSuffix) ||
                closers.contains(where:right.hasPrefix) || modifiers.contains(where:left.hasSuffix) ||
                ["解决","接触","调用","涉及"].contains(where:left.hasSuffix) && right.hasPrefix("到") ||
                ["电脑","系统","项目","软件","表格","文件夹"].contains(where:left.hasSuffix) && ["里","上","中"].contains(where:right.hasPrefix) ||
                ["不","没","最","把","被","跟","给","让","与","第","以及","还是说","比如说","那其实","也就是说","可能会","可不可以"].contains(where:left.hasSuffix) ||
                pronoun || ["用到","解决到","涉及到","谈到","讲到","说到","想到","结合","需要","能够","可以","会有","当中有","去","来去","掉"].contains(where:left.hasSuffix) ||
                left.hasSuffix("的") && ["这个","那个","这一","那一","一些","一部分","一个"].contains(where:right.hasPrefix)
            weak = CaptionText.badChineseBoundary(after:left,before:right) &&
                !["过去","通过","过来","地球","地区","得到","了解","啊"].contains(where:right.hasPrefix)
        }
    }
    static func sameSpeaker(_ a:Transcript.Word,_ b:Transcript.Word) -> Bool {
        a.speaker == nil || b.speaker == nil || a.speaker == b.speaker
    }
    static let expression = try! NSRegularExpression(pattern:#"(?i)https?://[^\s，。！？、；「」]+|[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}|(?:[a-z]\.){2,}|(?:[a-z]+\d*[-.])+(?:[a-z]+|\d+)(?:\.\d+)*|[+-－−]?(?:v)?\d+(?:[.,:，：]\d+)*(?:\s?(?:%|％|℃|°C|°F|km|mm|kg|ms|fps|cm|GB|KB|千瓦时|亿元|万元|公斤|分钟|小时|秒|年|月|日|公里|米|倍))?|C\+\+|[a-zA-Z]+(?:['’-][a-zA-Z]+)*"#)

    static func protectedTerms(_ text:String) -> [String] {
        let ns = text as NSString
        return expression.matches(in:text,range:NSRange(location:0,length:ns.length)).map { ns.substring(with:$0.range) }
    }

    static let constructions = ["是不是","可不可以","能不能","会不会","不一定","大多数","也就是说","越来越","或者说","要不要","大部分","不需要","有没有","可不可能"]
    /// Shared constraints for the renderer and optional review. Offsets refer to ASR tokens.
    static func safeSeams(_ words:[String], terms:[String] = []) -> Set<Int> {
        guard words.count > 1 else { return [] }
        var text = "", starts = [Int]()
        for i in words.indices {
            if i > 0 && CaptionText.needsSpace(between:words[i-1],and:words[i]) { text += " " }
            starts.append(text.utf16.count)
            text += words[i]
        }
        let ns = text as NSString
        var allowed = Set(words.indices.dropFirst())
        func protect(_ range:NSRange) {
            allowed = allowed.filter { starts[$0] <= range.location || starts[$0] >= NSMaxRange(range) }
        }
        let tokenizer = NLTokenizer(unit:.word)
        tokenizer.string = text
        tokenizer.enumerateTokens(in:text.startIndex..<text.endIndex) { range,_ in
            protect(NSRange(range,in:text))
            return true
        }
        for match in expression.matches(in:text,range:NSRange(location:0,length:ns.length)) { protect(match.range) }
        for name in CaptionReference.builtins + constructions + terms where name.count > 1 {
            var pos = 0
            while pos < ns.length {
                let r = ns.range(of:name,options:.caseInsensitive,range:NSRange(location:pos,length:ns.length-pos))
                if r.location == NSNotFound || r.length == 0 { break }
                protect(r)
                pos = NSMaxRange(r)
            }
        }
        return allowed
    }

    static func tokenized(_ input:[Transcript.Word]) -> [Transcript.Word] {
        var result:[Transcript.Word] = []
        for var w in input where w.start >= 0 && w.end > w.start && w.end.isFinite {
            w.text = CaptionText.normalize(w.text)
            guard !w.text.isEmpty else { continue }
            if let last = result.last, last.text == w.text && sameSpeaker(last,w) &&
                abs(last.start-w.start)<0.004 && abs(last.end-w.end)<0.008 { continue }
            if let i = result.indices.last, sameSpeaker(result[i],w), w.start-result[i].end < 0.35 {
                let a = result[i].text
                let joinDecimal = a.last.map({".,，:：-−".contains($0)}) == true && w.text.first?.isNumber == true &&
                    (a.dropLast().last?.isNumber == true || a.last == "-")
                let suffix = w.text.first.map({ "%％℃°".contains($0) }) == true && a.last?.isNumber == true
                if CaptionText.isPunctuationOnly(w.text) || joinDecimal || suffix {
                    result[i].text += w.text
                    result[i].end = max(result[i].end,w.end)
                    continue
                }
            }
            if CaptionText.isPunctuationOnly(w.text) { continue }
            result.append(w)
        }
        return result
    }
}

/// Only an in-memory job holds the supplied reference. It is never serialized
/// into a project, command log, process argument or user default.
enum CaptionService:String,CaseIterable {
    case device, flash, bridge
    static func choices(hasStorage:Bool) -> [CaptionService] {
        hasStorage ? [.device,.flash,.bridge] : [.device,.flash]
    }
    var label:String {
        switch self {
        case .device: return ui("本机识别","On this Mac")
        case .flash: return ui("豆包识别","Doubao")
        case .bridge: return ui("豆包（自有存储）","Doubao via storage")
        }
    }
    var explanation:String {
        switch self {
        case .device: return ui("音频留在本机。","Audio stays on this Mac.")
        case .flash: return ui("音频发给豆包，视频和整篇参考稿留在本机。","Doubao receives the audio. Video and full scripts stay on this Mac.")
        case .bridge: return ui("豆包从你的存储服务读取音频。识别结束后，Tan Cut：探咔会请求删除并核对结果。","Doubao reads audio from your storage. After transcription, Tan Cut：探咔 requests and verifies deletion.")
        }
    }
}

struct CaptionReference: Equatable {
    var service:CaptionService = .device
    var hints:[String] { allowTerms && service != .device ? terms : [] }
    private var anchors:[String:(Int,Character)] = [:]
    static func ==(a:Self,b:Self) -> Bool {
        a.text == b.text && a.terms == b.terms && a.allowReview == b.allowReview && a.allowTerms == b.allowTerms && a.service == b.service
    }
    let text:String
    var terms:[String]
    let isScript:Bool
    var allowTerms = false
    var allowReview = false
    static let maximum = 200_000
    static let builtins = ["Claude Code","Final Cut Pro","DaVinci Resolve","Adobe Premiere Pro","OpenAI","SkillHub","TanCool","ChatGPT","Codex CLI","Mac Dev","Tan Cut：探咔","Agent","MCP"]
    /// Apple's name tagger can miss an unquoted product name consisting of
    /// ordinary Mandarin words. Prefer recurring adjacent phrases with a noun
    /// at the start and varied context. Speech can also have verb compounds:
    /// those are weak line-break hints only, never terms to send or apply.
    static func recurringTerms(_ text:String, spoken:Bool = false) -> [String] {
        guard text.count >= 32,CaptionLanguage.chinese(text) else { return [] }
        let tagger = NLTagger(tagSchemes:[.lexicalClass])
        tagger.string = text
        var previous:Range<String.Index>?
        var counts = [String:Int](), before = [String:Set<Character>](), after = [String:Set<Character>]()
        tagger.enumerateTags(in:text.startIndex..<text.endIndex,unit:.word,scheme:.lexicalClass,options:[.omitWhitespace,.omitPunctuation]) { tag,r in
            if Task.isCancelled { return false }
            let value = text[r]
            guard (2...4).contains(value.count),value.allSatisfy({ CaptionLanguage.chinese(String($0)) }) else {
                previous = nil;return true
            }
            if let first = previous, first.upperBound == r.lowerBound,tag == .noun || tag == .verb {
                let word = String(text[first.lowerBound..<r.upperBound])
                if word.count <= 6 {
                    counts[word,default:0] += 1
                    before[word,default:[]].insert(text[..<first.lowerBound].last ?? " ")
                    after[word,default:[]].insert(text[r.upperBound...].first ?? " ")
                }
            }
            previous = tag == .noun || (spoken && tag == .verb) ? r : nil
            return true
        }
        return counts.keys.filter { key in
            spoken ? counts[key,default:0] >= 2 :
                counts[key,default:0] >= 3 && (before[key]?.count ?? 0) >= 2 && (after[key]?.count ?? 0) >= 2
        }.sorted { (-counts[$0,default:0],$0) < (-counts[$1,default:0],$1) }.prefix(24).map { $0 }
    }
    init(_ value:String = "") {
        let raw = String(value.prefix(Self.maximum)).trimmingCharacters(in:.whitespacesAndNewlines)
        text = raw
        let entries = raw.components(separatedBy:CharacterSet(charactersIn:"，,、；;|\n\t")).map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
        isScript = raw.contains(where:{"。！？!?".contains($0)}) ||
            raw.range(of:#"\.\s|[a-zA-Z]{3,}\.$"#,options:.regularExpression) != nil ||
            entries.contains { $0.count > 38 || ($0.count >= 13 && CaptionLanguage.chinese($0)) ||
                $0.split(whereSeparator:\.isWhitespace).count > 5 } || raw.count > 1200
        var list = [String]()
        if isScript {
            list += Self.recurringTerms(raw)
            let tagger = NLTagger(tagSchemes:[.nameType])
            tagger.string = raw
            tagger.enumerateTags(in:raw.startIndex..<raw.endIndex,unit:.word,scheme:.nameType,options:[.joinNames,.omitWhitespace,.omitPunctuation]) { tag,r in
                if tag == .personalName || tag == .organizationName || tag == .placeName {
                    list.append(String(raw[r]))
                }
                return list.count < 96
            }
            let regex = try! NSRegularExpression(pattern:#"(?:[A-Z][a-zA-Z0-9.+_-]*(?: +[A-Z][a-zA-Z0-9.+_-]*){0,3})|[「“《]([^」”》]{2,20})[」”》]"#)
            let ns = raw as NSString
            for m in regex.matches(in:raw,range:NSRange(location:0,length:ns.length)).prefix(180) {
                list.append(ns.substring(with:m.range(at:1).location == NSNotFound ? m.range : m.range(at:1)))
            }
        } else { list = entries }
        var seen = Set<String>()
        terms = Array(list.filter { [isScript] term in
            term.count > 1 && term.count < 65 &&
            (!isScript || (term != raw && !term.contains(where:{"。！？!?\n\r".contains($0)}))) &&
            seen.insert(term.lowercased()).inserted
        }.prefix(120))
        if isScript {
            var letters = [Character]()
            for c in text.lowercased() {
                if "。！？，；：,.!?".contains(c) {
                    if letters.count >= 7 {
                        let key = String(letters.suffix(7))
                        anchors[key] = (anchors[key] == nil ? letters.count : -1,c)
                    }
                } else if !c.isWhitespace { letters.append(c) }
            }
        }
    }

    /// All replacements preserve the lexical stream. Rare, monotone, exact anchors
    /// may restore punctuation, never insert text from a skipped or conflicting line.
    func prepare(_ input:[Transcript.Word]) -> [Transcript.Word] {
        var tokens = CaptionLanguage.tokenized(input)
        guard !tokens.isEmpty else { return [] }
        // An ASR token may join two initialisms. Restore only a unique pair
        // from this reference while keeping the single original time anchor.
        let abbreviations = self.terms.filter { term in
            (2...12).contains(term.count) && term.allSatisfy { $0.isASCII && $0.isLetter } &&
            term.filter(\.isUppercase).count >= 2
        }
        if abbreviations.count >= 2 {
            let names = Dictionary(abbreviations.map { ($0.lowercased(),$0) },uniquingKeysWith:{ a,_ in a })
            let exact = Set(self.terms.map { $0.lowercased() })
            for i in tokens.indices {
                let token = tokens[i].text
                let part = token.prefix(while:{$0.isASCII && $0.isLetter})
                let key = part.lowercased()
                guard (4...24).contains(key.count),!exact.contains(key),
                      token.dropFirst(part.count).allSatisfy({"。！？；，、,.!?;".contains($0)}) else { continue }
                var pairs = [String]()
                for k in 2...(key.count-2) {
                    if let a = names[String(key.prefix(k))],let b = names[String(key.dropFirst(k))] {
                        pairs.append(a+" "+b)
                    }
                }
                if pairs.count == 1 { tokens[i].text = pairs[0]+token.dropFirst(part.count) }
            }
        }
        let terms = self.terms + Self.builtins
        let groups = Dictionary(grouping:terms,by:{ $0.lowercased().filter { !$0.isWhitespace }.first ?? " " })
        var corrected = [Transcript.Word]()
        corrected.reserveCapacity(tokens.count)
        var i = 0
        while i < tokens.count {
            let first = tokens[i].text.lowercased().first ?? " "
            var best:(Int,String)?
            for term in groups[first] ?? [] {
                let key = term.lowercased().filter { !$0.isWhitespace }
                var name = ""
                for j in i..<min(tokens.count,i+12) {
                    if j>i && (tokens[j].start-tokens[j-1].end>0.55 || !CaptionLanguage.sameSpeaker(tokens[j-1],tokens[j])) { break }
                    let part = tokens[j].text
                    let base = String(part.reversed().drop(while:{"。！？；，、,.!?;".contains($0)}).reversed())
                    name += base.lowercased().filter { !$0.isWhitespace }
                    if name == key {
                        if best == nil || best!.0 < j { best = (j,term+part.dropFirst(base.count)) }
                        break
                    }
                    if base != part || !key.hasPrefix(name) { break }
                }
            }
            if let (j,term) = best {
                if j == i { tokens[i].text = term }
                else if CaptionLanguage.chinese(term), tokens[i...j].map(\.text).joined() == term {
                    // The line breaker protects the exact span. Do not turn
                    // a correctly heard name into a single time anchor.
                    corrected.append(contentsOf:tokens[i...j]); i = j+1; continue
                } else if !term.contains(" ") {
                    tokens[i].text = term
                    tokens[i].end = tokens[j].end
                    corrected.append(tokens[i]); i = j+1; continue
                } else {
                    let parts = term.split(separator:" ").map(String.init)
                    if parts.count == j-i+1 {
                        for k in parts.indices { tokens[i+k].text = parts[k] }
                    }
                    corrected.append(contentsOf:tokens[i..<j])
                    i = j
                }
            }
            corrected.append(tokens[i])
            i += 1
        }
        tokens = corrected
        if !anchors.isEmpty {
            var near = "", cursor = 0
            for k in tokens.indices {
                let t = tokens[k].text
                near = String((near + t.lowercased().filter { !$0.isWhitespace && !"。！？，；：,.!?".contains($0) }).suffix(7))
                guard let (n,sign) = anchors[near], n > cursor,
                      !CaptionText.endsSentence(t), !CaptionText.endsClause(t),
                      t.last?.isNumber != true else { continue }
                tokens[k].text.append(sign)
                cursor = n
            }
        }
        // A recording can switch languages after an intro or between speakers.
        // Restore punctuation in the language of each spoken phrase.
        var zh = false, length = 0, clauseLength = 0
        for k in tokens.indices {
            let value = tokens[k].text
            zh = zh || CaptionLanguage.chinese(value)
            length += value.count
            clauseLength += value.count
            if CaptionText.endsSentence(value) {
                if zh && value.hasSuffix("。") {
                    let question = tokens[max(0,k-23)...k].map(\.text).joined()
                        .split(whereSeparator:{ "，。！？；".contains($0) }).last ?? ""
                    if question.hasPrefix("请问") ||
                        (["您","你"].contains(where:question.hasPrefix) &&
                         ["有什么","怎么","能不能","是否","为什么","哪些","怎么看"].contains(where:question.contains)) {
                        tokens[k].text = value.dropLast()+"？"
                    }
                }
                length = 0; clauseLength = 0; zh = false; continue
            }
            let next = k+1 < tokens.count ? tokens[k+1] : nil
            let pause = next.map { $0.start-tokens[k].end } ?? 5
            let nextSpeaker = next.map { !CaptionLanguage.sameSpeaker(tokens[k],$0) } ?? true
            if CaptionText.endsClause(value) { clauseLength = 0; continue }
            if zh && next != nil && !nextSpeaker && pause < 1.25 {
                let joint = CaptionLanguage.Joint(tokens,k+1)
                let right = tokens[k+1].text
                if joint.question && (joint.answer || right.hasPrefix("那") || pause > 0.30) {
                    tokens[k].text += "？"
                    length = 0;clauseLength = 0;zh = false
                    continue
                }
                if joint.unfinished || joint.continuation || joint.depends || (joint.weak && !joint.launch && pause < 0.83) { continue }
                // Continuous interviews often have no empty frames between
                // clauses. Use discourse cues, never a fixed character cut.
                if clauseLength >= 9 && !joint.weak && (joint.transition || (joint.launch && length >= 37)) {
                    let continuation = ["以","哪","包","或"].contains(right) || right.hasPrefix("有")
                    if !continuation && (length >= 46 || (joint.transition && length >= 26)) {
                        tokens[k].text += "。"
                        length = 0;zh = false
                    } else {
                        tokens[k].text += "，"
                    }
                    clauseLength = 0
                    continue
                }
            }
            if nextSpeaker || pause >= 0.83 || (pause > 0.40 && length >= (zh ? 31 : 92)) {
                let q = value.last.map { "吗呢么".contains($0) } == true
                tokens[k].text += zh ? (q ? "？" : "。") : "."
                length = 0; clauseLength = 0; zh = false
            } else if pause >= 0.31 && length >= (zh ? 7 : 22),
                      let next, !CaptionText.badChineseBoundary(after:value,before:next.text) {
                tokens[k].text += zh ? "，" : ","
                clauseLength = 0
            }
        }
        return tokens
    }
}

/// Bounded shortest path over word boundaries. The cells are actual advances
/// measured with the system font renderer, not UTF-16 character counts.
enum SpeechSegmentation {
    private static let pairedEnglish = try! NSRegularExpression(pattern:#"(?i)(?<![a-z])[a-z]{2,12} (?:and|or|vs) [a-z]{2,12}(?![a-z])"#)
    static func make(_ input:[Transcript.Word],reference:CaptionReference,style:CaptionStyle,
                     size:CGSize) -> [SpeechCue] {
        layout(reference.prepare(input),reference:reference,style:style,size:size)
    }

    /// Already aligned words must not pass through spelling or time normalization twice.
    static func layout(_ w:[Transcript.Word], reference:CaptionReference, style:CaptionStyle,
                       size:CGSize) -> [SpeechCue] {
        guard !w.isEmpty else { return [] }
        let n = w.count
        let han = w.map { CaptionLanguage.chinese($0.text) }
        var protected = Set<Int>(), soft = Set<Int>(), repeated = Set<Int>()
        var phrase = "", starts = [Int](), position = 0
        for i in w.indices {
            if i > 0 && CaptionText.proseSpace(w[i-1].text,w[i].text) { phrase.append(" "); position += 1 }
            starts.append(position)
            phrase.append(w[i].text)
            position += w[i].text.utf16.count
        }
        let source = phrase as NSString
        func protect(_ r:NSRange,_ weak:Bool = false, recurring:Bool = false) {
            var lo = 0, hi = n
            while lo < hi {
                let m = (lo+hi)/2
                if starts[m] <= r.location { lo = m+1 } else { hi = m }
            }
            var j = lo
            while j < n && starts[j] < NSMaxRange(r) {
                if recurring { repeated.insert(j) }
                else if weak { soft.insert(j) } else { protected.insert(j) }
                j += 1
            }
        }
        let tokenizer = NLTokenizer(unit:.word)
        let text = source as String
        tokenizer.string = text
        var usage = [String:Int]()
        tokenizer.enumerateTokens(in:text.startIndex..<text.endIndex) { r,_ in
            let part = text[r]
            if (2...4).contains(part.count),part.allSatisfy({CaptionLanguage.chinese(String($0))}) {
                usage[String(part),default:0] += 1
            }
            protect(NSRange(r,in:text),true); return true
        }
        // A name may be pronounced many times without being in a glossary.
        // Use local recurrence to prevent awkward breaks, never to respell
        // speech or add anything to a cloud request.
        let phrases = CaptionReference.recurringTerms(text,spoken:true)
        if !reference.terms.isEmpty || !phrases.isEmpty {
            var glossary = CaptionTermIndex(reference.terms + phrases)
            var position = 0, offset = 0
            let chars = Array(text)
            for match in glossary.likelyNames(text) {
                while position < match.span.lowerBound {
                    offset += chars[position].utf16.count
                    position += 1
                }
                let length = chars[match.span].reduce(0) { $0+$1.utf16.count }
                protect(NSRange(location:offset,length:length))
            }
        }
        for m in CaptionLanguage.expression.matches(in:text,range:NSRange(location:0,length:source.length)) {
            let word = source.substring(with:m.range)
            if word.contains(where:{$0.isNumber || ".@:/-+".contains($0)}) && word.count < 96 { protect(m.range) }
        }
        // One misheard character can make the tokenizer split a familiar
        // word differently. Protect repeated words in this take, including
        // occurrences after an unfamiliar prefix. No spelling is changed.
        let recurring = usage.filter { $0.value >= 3 }.sorted { a,b in
            a.value != b.value ? a.value > b.value : a.key < b.key
        }.prefix(32).map(\.key)
        let exact = Set(reference.terms + CaptionReference.builtins + CaptionLanguage.constructions)
        for match in pairedEnglish.matches(in:text,range:NSRange(location:0,length:source.length)) { protect(match.range,true) }
        for term in exact.union(recurring).union(phrases) {
            let value = term.trimmingCharacters(in:.whitespacesAndNewlines)
            guard value.count > 1 else { continue }
            var pos = 0
            while pos < source.length {
                let match = source.range(of:value,options:.caseInsensitive,range:NSRange(location:pos,length:source.length-pos))
                if match.location == NSNotFound { break }
                protect(match,recurring:!exact.contains(term))
                pos = NSMaxRange(match)
            }
        }
        let height = max(1,min(size.width,size.height))
        let fontSize = CGFloat(style.size) * height/1080
        let font = style.fontName.flatMap { NSFont(name:$0,size:fontSize) } ?? NSFont.systemFont(ofSize:fontSize,weight:style.isBold ? .heavy : .medium)
        let usable = size.width*0.86 - fontSize*(style.background ? 0.65 : 0.23)
        let attributes: [NSAttributedString.Key:Any] = [.font:font,.kern:fontSize*(style.tracking ?? 0)/100]
        let widths = w.indices.map { i in
            let limit = min(usable,fontSize*(han[i] ? 16.0 : 22.0))
            let t = han[i] ? CaptionLanguage.screen(w[i].text) : w[i].text
            return Double((t as NSString).size(withAttributes:attributes).width / max(1,limit))
        }
        // Prefer preserving noun compounds and introducing a new subject at a
        // clause boundary. System tags are hints, not edits to the transcript.
        var syntax = [Int:Double]()
        let positions = Dictionary(starts.enumerated().map { ($1,$0) },uniquingKeysWith:{ a,_ in a })
        let grammar = NLTagger(tagSchemes:[.lexicalClass])
        grammar.string = text
        var lastTag:NLTag?, lastEnd = 0
        grammar.enumerateTags(in:text.startIndex..<text.endIndex,unit:.word,scheme:.lexicalClass) { tag,range in
            let r = NSRange(range,in:text)
            defer { lastTag = tag; lastEnd = NSMaxRange(r) }
            guard let pos = positions[r.location],pos > 0,r.location == lastEnd,han[pos] else { return true }
            if tag == .noun && (lastTag == .noun || lastTag == .adjective) { syntax[pos] = 9 }
            if tag == .pronoun && lastTag == .noun { syntax[pos] = -2 }
            if tag == .adjective && lastTag == .adverb { syntax[pos] = 8 }
            if tag == .pronoun && lastTag == .verb && text[range].count > 1 { syntax[pos] = 4 }
            return true
        }
        // A repeated two-character name may be tokenized as two isolated words.
        // Only raise the cost when the same pair occurs in varied contexts.
        var pairs = [String:[Int]]()
        for i in 1..<n where han[i-1] && han[i] && w[i-1].text.count == 1 && w[i].text.count == 1 {
            pairs[w[i-1].text+w[i].text,default:[]].append(i)
        }
        for indices in pairs.values where indices.count >= 3 {
            let before = Set(indices.compactMap { $0 > 1 ? w[$0-2].text : nil })
            let after = Set(indices.compactMap { $0+1 < n ? w[$0+1].text : nil })
            if before.count > 1 && after.count > 1 {
                for i in indices where syntax[i] == nil && !CaptionText.badChineseBoundary(after:w[i-1].text,before:w[i].text) { syntax[i] = 5 }
            }
        }
        var hard = Set<Int>()
        var border = Array(repeating:0.0,count:n+1)
        for i in 1..<n {
            let a = w[i-1], b = w[i], gap = b.start-a.end
            if !CaptionLanguage.sameSpeaker(a,b) || gap >= 1.25 { hard.insert(i); protected.remove(i); continue }
            if protected.contains(i) { continue }
            let sentence = CaptionText.endsSentence(a.text), clause = CaptionText.endsClause(a.text)
            if sentence { border[i] = -8 }
            else if clause { border[i] = -4.8 }
            else if gap >= 0.7 { border[i] = -6 }
            else if gap >= 0.3 { border[i] = -3 }
            if han[i-1] || han[i] {
                let joint = CaptionLanguage.Joint(w,i)
                if joint.classifier && !sentence && !clause { protected.insert(i);continue }
                if !sentence && joint.unfinished { border[i] += 18 }
                if !sentence && !clause {
                    if joint.continuation { border[i] += 28 }
                    if joint.phraseStart && !joint.unfinished && !joint.continuation {
                        border[i] -= joint.launch ? 1.0 : 3.6
                    }
                }
                if joint.depends && !sentence && !clause { border[i] += 32 }
                else if !sentence && !clause && joint.weak { border[i] += 17 }
                if joint.predicateStart && !joint.continuation && !joint.depends && !joint.unfinished && !sentence && !clause {
                    border[i] = min(border[i], -2.8)
                }

                if joint.launch && !joint.depends && !sentence && !clause { border[i] -= 3.2 }
                if !sentence && !clause {
                    let right = CaptionLanguage.screen(w[i..<min(n,i+4)].map(\.text).joined())
                    if right.hasPrefix("和") && !soft.contains(i) { border[i] -= 3 }
                    if ["哪些是","也就是说","在我的","还有什么","会不会","可不可以","我们可以","在工作","有很多","那我们"].contains(where:right.hasPrefix) { border[i] -= 4 }
                    if ["啊","呃","嗯"].contains(where:right.hasPrefix) { border[i] += 2 }
                    if right.hasPrefix("啊那") { border[i] -= 5 }
                    if a.text.count == 1 && b.text == a.text && b.text != "等" { border[i] += 8 }
                    if right.hasPrefix("就是") && !joint.depends && !joint.continuation && !right.hasPrefix("就是呃") { border[i] -= 3 }
                    if right.hasPrefix("等等") { border[i] += 6 }
                    if ["所以","但是","然而","去解决","去完成"].contains(where:right.hasPrefix) { border[i] -= 5 }
                    if right.hasPrefix("不需要") { border[i] -= 5 }
                    if right.hasPrefix("那些") || right.hasPrefix("这些") { border[i] -= 4 }
                    if ["那我","像刚","那就","这类","这种","是不是","可以用"].contains(where:right.hasPrefix) {
                        border[i] -= 5
                    }
                    // Relative clauses and repeated questions may end in 的.
                    // A fresh subject after it outweighs the weak particle rule.
                    if a.text.hasSuffix("的") && ["哪些是","哪些不","哪些可","哪些能","以及","然后","但是"].contains(where:right.hasPrefix) {
                        border[i] = -9
                    }
                    if ["大多数","有一些","这个","那种","一种","一个","一段"].contains(where:right.hasPrefix) { border[i] -= 2 }
                }
                if !sentence && !clause && ["呃","啊","嗯"].contains(CaptionLanguage.screen(a.text)) { border[i] += 5 }
                if sentence && (joint.answer || ["呃","啊","嗯"].contains(CaptionLanguage.screen(b.text))) { border[i] -= 3 }
                if sentence && joint.answer && gap < 0.2 { border[i] -= 3 }
                if !sentence && !clause {
                    border[i] += syntax[i] ?? 0
                    if repeated.contains(i) { border[i] += 42 }
                    else if soft.contains(i), CaptionLanguage.chinese(a.text+b.text) { border[i] += 46 }
                }
            }
            if !han[i-1] && !han[i] && soft.contains(i) && !sentence && !clause { border[i] += 24 }
            if ["no","not","the","an","a","to","of","and","or","but","for","with","in"].contains(a.text.lowercased()) {
                border[i] += 19
            }
        }
        var cost = Array(repeating:Double.infinity,count:n+1), prev = Array(repeating:0,count:n+1)
        cost[0] = 0
        for end in 1...n {
            if protected.contains(end) { continue }
            var width = 0.0, letters = 0, inside = 0.0, zh = false
            for j in stride(from:end-1,through:0,by:-1) {
                zh = zh || han[j]
                width += widths[j]
                letters += w[j].text.count
                if j+1 < end {
                    if hard.contains(j+1) { break }
                    if CaptionText.proseSpace(w[j].text,w[j+1].text) { width += 0.017 }
                    if border[j+1] < 0 {
                        inside += -border[j+1] * 0.59
                        if han[j] && CaptionText.endsSentence(w[j].text) { inside += 4 }
                    }
                }
                let length = w[end-1].end-w[j].start
                if !cost[j].isFinite { continue }
                var score = 5.4 + inside + border[end]
                score += pow(max(0,width-1),2)*(zh ? 132 : 43) + max(0,width-1.88)*80
                if zh {
                    score += max(0,width-1)*20 + pow(max(0,width-0.92),2)*14
                    // Avoid a full first row followed by a four-character tail.
                    if j > 0 || end < n { score += pow(max(0,0.62-width),2)*28 }
                }
                score += pow(max(0,length-5.3),2)*9
                let reading = Double(letters)/(zh ? 9 : 17)
                score += pow(max(0,reading-max(1,length)),2)*1.2
                if length < 0.8 { score += 7*(0.8-length) }
                if end < n && w[end].start-w[j].start < 0.66 { score += 12 }
                if letters <= (zh ? 2 : 4) { score += 8 }
                if zh && letters <= 4 && (j == 0 || !CaptionText.endsSentence(w[j-1].text)) { score += 5 }
                if zh && end-j == 1 && CaptionLanguage.screen(w[j].text).count == 1 &&
                    ((j > 0 && !hard.contains(j)) || (end < n && !hard.contains(end))) { score += 18 }
                if cost[j]+score < cost[end] { cost[end] = cost[j]+score; prev[end] = j }
                if length >= 7 || width >= 2.1 || end-j > 90 { break }
            }
        }
        var results = [SpeechCue](), end = n
        while end > 0 {
            let from = prev[end]
            let words = Array(w[from..<end])
            let zh = han[from..<end].contains(true)
            var cue = SpeechCue(words:words,suppressPunctuation:zh)
            let length = max(0.93,cue.until-cue.from)
            if words.contains(where:{$0.uncertainSource == true}) { cue.review = "mix" }
            else if widths[from..<end].reduce(0,+)>1.94 { cue.review = "width" }
            else if Double(cue.shown.count)/length > (zh ? 12.5 : 22) { cue.review = "fast" }
            results.append(cue)
            end = from
        }
        return results.reversed()
    }
}
