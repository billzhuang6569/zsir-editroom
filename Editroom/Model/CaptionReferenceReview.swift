import Foundation

/// A reference may help find a typo. It is never evidence that something was
/// said. This index and its proposals live only in the current editor session.
struct CaptionTermIndex {
    struct EnglishName {
        let display:String
        let compact:String
        let multipleWords:Bool
        init?(_ term:String) {
            let parts = term.split(separator:" ")
            guard (1...4).contains(parts.count),
                  parts.allSatisfy({$0.count >= 2 && $0.allSatisfy({$0.isASCII && $0.isLetter})}) else { return nil }
            let letters = parts.joined().lowercased()
            guard (5...32).contains(letters.count) else { return nil }
            display = term
            compact = letters
            multipleWords = parts.count > 1
        }
    }
    let english:[Character:[EnglishName]]
    private let names:[Character:[(offset:Int,term:String)]]
    let exact:Set<String>
    private var pronunciations:[Character:String] = [:]
    private static let latin = try! NSRegularExpression(pattern:#"(?<![A-Za-z0-9+_.@/-])[A-Za-z]{5,32}(?![A-Za-z0-9+_@/-]|\.[A-Za-z0-9])"#)
    private static let protected = Set("一二三四五六七八九十百千万亿零两不没无否非勿别未禁莫只须必元年秒分点")
    init(_ terms:[String]) {
        exact = Set(terms.map { $0.lowercased() })
        english = .init(grouping:terms.compactMap(EnglishName.init),by:{ $0.compact.first! })
        let people = terms.filter { term in
            (2...6).contains(term.count) && term.allSatisfy { CaptionLanguage.chinese(String($0)) && !Self.protected.contains($0) }
        }
        // At least one unchanged character must anchor every candidate. An
        // interior character is often all that survives a mixed-language pass.
        var index = [Character:[(Int,String)]]()
        for term in people {
            for (i,ch) in term.enumerated() { index[ch,default:[]].append((i,term)) }
        }
        names = index
    }
    private mutating func pronunciation(_ char:Character) -> String {
        if let p = pronunciations[char] { return p }
        let value = String(char).applyingTransform(.toLatin,reverse:false) ?? ""
        pronunciations[char] = value
        return value
    }
    private func closeSpelling(_ a:String,_ b:String) -> Bool {
        guard a != b, abs(a.count-b.count) <= 1 else { return false }
        if b.count >= 6 && a == b.dropLast() { return true }
        guard a.last == b.last else { return false }
        if a.count == b.count { return zip(a,b).lazy.filter { $0 != $1 }.prefix(2).count == 1 }
        return a.difference(from:b).count == 1
    }
    /// In Chinese speech a product name can become one run of Latin letters.
    /// Only consider an explicit reference with matching ends. Two dropped
    /// letters are allowed for a long *multi-word* name, never substitutions.
    private func matches(_ spoken:String,_ name:EnglishName) -> Bool {
        let target = name.compact
        if !name.multipleWords { return closeSpelling(spoken,target) }
        if spoken == target { return true }
        guard spoken.count >= 8, target.hasPrefix(spoken.prefix(3)), target.hasSuffix(spoken.suffix(2)) else { return false }
        return closeSpelling(spoken,target) ||
            (target.count == spoken.count + 2 && target.difference(from:spoken).count == 2)
    }
    /// A tentative match is useful for keeping a name together. Changing any
    /// actual letters still needs the editor's approval in the review list.
    mutating func likelyNames(_ row:String) -> [(span:Range<Int>,term:String)] {
        guard !names.isEmpty else { return [] }
        let chars = Array(row)
        var checked = [Int:Set<String>]()
        var hits = [Range<Int>:Set<String>]()
        var exactRanges = Set<Range<Int>>()
        for (i,ch) in chars.enumerated() {
            for (offset,target) in names[ch] ?? [] {
                let start = i-offset
                guard start >= 0, start+target.count <= chars.count,
                      checked[start,default:[]].insert(target).inserted else { continue }
                let span = start..<(start+target.count)
                let delta = zip(chars[span],target).filter { $0 != $1 }
                if delta.isEmpty { exactRanges.insert(span); continue }
                guard target.count >= 4 || delta.count == 1 else { continue }
                var same = true
                for (a,b) in delta {
                    let verifyOnly = a == "非" && target.count >= 4
                    guard (!Self.protected.contains(a) || verifyOnly), CaptionLanguage.chinese(String(a)) else { same = false; break }
                    let x = pronunciation(a), y = pronunciation(b)
                    if !x.isEmpty && x == y { continue }
                    guard target.count >= 3, !x.isEmpty, !y.isEmpty else { same = false; break }
                    let u = x.folding(options:.diacriticInsensitive,locale:nil)
                    let v = y.folding(options:.diacriticInsensitive,locale:nil)
                    if u == v { continue }
                    // Allow a reversed vowel pair only with three other
                    // identical characters. Never generalize by edit distance.
                    guard target.count >= 4,delta.count == 1,u.count >= 3,
                          u.dropLast(2) == v.dropLast(2), u.suffix(2).allSatisfy({"aeiou".contains($0)}),
                          u.suffix(2).elementsEqual(v.suffix(2).reversed()) else { same = false;break }
                }
                if same { hits[span,default:[]].insert(target) }
            }
        }
        // Compare only neighbouring spans. Running this on the whole take
        // must not scan a long glossary again for every word.
        var exactLengths = [Int:Int](), nearby = [Int:Int]()
        for span in exactRanges {
            for pos in span { exactLengths[pos] = max(exactLengths[pos] ?? 0,span.count) }
        }
        for span in hits.keys {
            for pos in span {
                if abs(nearby[pos] ?? 0) == span.count { nearby[pos] = -span.count }
                else if abs(nearby[pos] ?? 0) < span.count { nearby[pos] = span.count }
            }
        }
        let spans = hits.keys.sorted { ($0.lowerBound,-$0.count) < ($1.lowerBound,-$1.count) }
        return spans.compactMap { span in
            guard hits[span]?.count == 1,let target = hits[span]?.first,
                  span.allSatisfy({ (exactLengths[$0] ?? 0) < span.count && nearby[$0] == span.count })
            else { return nil }
            return (span,target)
        }
    }
    mutating func spelling(in row:String) -> String? {
        // Offer just one unambiguous near match at a time. Ignore commands,
        // abbreviations, measurements, numbers, modifiers and user corrections.
        if !english.isEmpty {
            for m in Self.latin.matches(in:row,range:NSRange(row.startIndex...,in:row)) {
                guard let r = Range(m.range,in:row) else { continue }
                let token = row[r].lowercased()
                guard !exact.contains(token), let first = token.first, let group = english[first] else { continue }
                let alternatives = group.filter { matches(token,$0) }
                if alternatives.count == 1 { return row.replacingCharacters(in:r,with:alternatives[0].display) }
            }
        }
        guard let match = likelyNames(row).first else { return nil }
        var result = Array(row)
        result.replaceSubrange(match.span,with:match.term)
        return String(result)
    }
}

private struct ReferenceFigures {
    private static let numbers = try! NSRegularExpression(pattern:#"(?<![A-Za-z0-9])[-+]?[0-9]+(?:[.:,][0-9]+)*[%％]?(?![A-Za-z0-9])"#)
    private var values = [String:String]()
    /// Require at least six matching context characters and a unique anchor
    /// in the script. A number disagreement is listen-only, never one-click.
    static func each(_ text:String, _ body:(String,String,Range<String.Index>)->Void) {
        for m in numbers.matches(in:text,range:NSRange(text.startIndex...,in:text)) {
            guard let r = Range(m.range,in:text) else { continue }
            let prefix = text[..<r.lowerBound].suffix(16)
            let suffix = text[r.upperBound...].prefix(16)
            let left = prefix.lowercased().filter { $0.isLetter }.suffix(5)
            let right = suffix.lowercased().filter { $0.isLetter }.prefix(5)
            guard min(left.count,right.count) >= 2, left.count+right.count >= 6 else { continue }
            // Also index less context for a caption boundary inside a sentence.
            for a in 2...left.count {
                for b in 2...right.count where a+b >= 6 {
                    body(String(left.suffix(a))+"|"+String(right.prefix(b)),String(text[r]),r)
                }
            }
        }
    }
    init(_ text:String) {
        Self.each(text) { key,value,_ in values[key] = values[key] == nil ? value : "" }
    }
    func compare(_ row:String) -> String? {
        guard !values.isEmpty else { return nil }
        var possible = Set<String>()
        Self.each(row) { key,heard,r in
            if let n = values[key], !n.isEmpty, n != heard {
                possible.insert(row.replacingCharacters(in:r,with:n))
            }
        }
        return possible.count == 1 ? possible.first : nil
    }
}

extension CaptionReference {
    func comparisons(in project:Project,targets:Set<UUID>) -> [CaptionDifference] {
        guard !text.isEmpty || !terms.isEmpty else { return [] }
        var glossary = CaptionTermIndex(terms)
        let numbers = ReferenceFigures(isScript ? text : "")
        var result = [CaptionDifference]()
        for clip in project.captionedClips where targets.contains(clip.id) {
            for cue in clip.captionSheet ?? [] where !cue.protectedChange && cue.from >= clip.sourceStart-0.0005 &&
                cue.until <= clip.sourceStart+clip.sourceLength+0.0005 {
                guard !Task.isCancelled else { return [] }
                let fact = numbers.compare(cue.shown)
                guard let alternate = fact ?? glossary.spelling(in:cue.shown) else { continue }
                var suggestion = cue
                suggestion.revise(alternate)
                guard suggestion.shown == alternate, suggestion.shown != cue.shown else { continue }
                let at = clip.start + clip.timelineSpan(from:clip.sourceStart,to:max(cue.from,clip.sourceStart))
                let negation = cue.shown.filter{$0 == "非"}.count != alternate.filter{$0 == "非"}.count
                let origin:CaptionDifference.Origin = fact != nil ? .number : negation ? .meaning : .term
                result.append(.init(clipID:clip.id,key:cue.id,time:at,original:[cue],
                    suggestion:.init(keys:[cue.id],suggested:[suggestion]),origin:origin))
            }
        }
        return result.sorted { $0.time < $1.time }
    }
}

extension EditorModel {
    var pendingCaptionDifferences:[CaptionDifference] {
        let existing = project.captionDifferences
        guard !referenceDifferences.isEmpty else { return existing }
        let byClip = Dictionary(grouping:referenceDifferences,by:\.clipID)
        var list = existing
        for clip in project.captionedClips {
            guard let pending = byClip[clip.id],let sheet = clip.captionSheet else { continue }
            let byKey = Dictionary(grouping:pending,by:\.key)
            for cue in sheet {
                guard let item = byKey[cue.id]?.first,item.original.first == cue,
                      cue.from >= clip.sourceStart-0.0005,cue.until <= clip.sourceStart+clip.sourceLength+0.0005 else { continue }
                let time = clip.start+clip.timelineSpan(from:clip.sourceStart,to:max(clip.sourceStart,cue.from))
                if abs(time-item.time) < 0.0005 { list.append(item) }
            }
        }
        return list.sorted { $0.time < $1.time }
    }

    func decideReference(_ item:CaptionDifference,accept:Bool) {
        guard currentCaptionTrack?.role == .original, !captionReadOnly, !captionRecognitionActive, !translation.active,
              pendingCaptionDifferences.contains(item), let i = project.index(of:item.clipID),
              !project.isLocked(project.clips[i].trackID) else { return }
        if accept {
            guard item.origin == .term,let changed = item.suggestion.suggested.first,
                  let at = project.clips[i].captionSheet?.firstIndex(where:{$0.id == item.key}) else { return }
            mutate { $0.clips[i].captionSheet?[at] = changed }
            guard project.clips[i].captionSheet?[at] == changed else { return }
        }
        referenceDifferences.removeAll { $0.id == item.id }
        inspectedCaptionDifference = nil
    }
}
