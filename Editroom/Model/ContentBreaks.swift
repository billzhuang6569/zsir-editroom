import Foundation

/// WebKit caret positions count UTF-16 units. A boundary between spoken words
/// belongs to the next word, never to a character index in the entire document.
struct ContentBreak: Codable, Equatable {
    typealias Map = [String:[ContentBreak]]
    enum Kind: String, Codable { case paragraph, line, join }
    let offset: Int
    let kind: Kind

    static func index(_ offset:Int,in text:String) -> String.Index? {
        guard offset >= 0, offset < text.utf16.count else { return nil }
        let i = String.Index(utf16Offset:offset,in:text)
        return text.indices.contains(i) ? i : nil
    }
}

extension ContentDocument {
    private func layout(in p:Project) -> ContentBreak.Map? {
        if let id = assetID { return p.sourceBreaks?[id] }
        return p.timelineBreaks
    }

    /// Apply decisions after automatic segmentation, so editing a line never
    /// changes all later automatic pauses. A word can span two visual lines but
    /// still has exactly one ID, source clock, list of uses and quote anchor.
    mutating func applyBreaks(in p:Project) {
        let edits = layout(in:p)
        var previous = 0, paragraph = 0
        for i in words.indices {
            let w = words[i]
            let automatic = i > 0 && w.paragraph != previous
            previous = w.paragraph
            if automatic { inferredHeads.insert(w.id) }
            guard let rows = edits?[w.id] else {
                if automatic { paragraph += 1 }
                if w.paragraph != paragraph { words[i].paragraph = paragraph }
                continue
            }
            // A shorter replacement word may no longer have this boundary.
            var seen = Set<Int>()
            let safe = rows.filter {
                ($0.offset > 0 || i > 0) && ($0.offset == 0 || $0.kind != .join) &&
                ContentBreak.index($0.offset,in:w.text) != nil && seen.insert($0.offset).inserted
            }.sorted { $0.offset < $1.offset }
            let before = safe.first(where:{ $0.offset == 0 })?.kind
            let starts = before.map { $0 == .paragraph } ?? automatic
            if starts { paragraph += 1 }
            if i > 0 {
                // Logical word spacing still matters for cross-line searches.
                // The renderer and clipboard suppress a leading space after a break.
                words[i].space = Self.needsSpace(words[i-1].text,w.text)
            }
            words[i].paragraph = paragraph
            words[i].breaks = safe.isEmpty ? nil : safe
            paragraph = words[i].lastParagraph
        }
    }

    @discardableResult
    func setBreak(_ kind:ContentBreak.Kind,word i:Int,offset:Int,in p:inout Project) -> Bool {
        guard words.indices.contains(i), i > 0 || offset > 0,
              ContentBreak.index(offset,in:words[i].text) != nil else { return false }
        let w = words[i], automatic = offset == 0 && inferredHeads.contains(w.id)
        var changes = layout(in:p) ?? [:]
        var entries = changes[w.id] ?? []
        let initial:ContentBreak.Kind = automatic ? .paragraph : .join
        guard (entries.first(where:{ $0.offset == offset })?.kind ?? initial) != kind else { return false }
        entries.removeAll { $0.offset == offset }
        if kind != initial { entries.append(ContentBreak(offset:offset,kind:kind)) }
        changes[w.id] = entries.isEmpty ? nil : entries.sorted { $0.offset < $1.offset }
        if let id = assetID {
            guard p.asset(id) != nil else { return false }
            var pool = p.sourceBreaks ?? [:]
            pool[id] = changes.isEmpty ? nil : changes
            p.sourceBreaks = pool.isEmpty ? nil : pool
        } else {
            p.timelineBreaks = changes.isEmpty ? nil : changes
        }
        return true
    }

    /// Clipboard text follows the visible manuscript. The underlying quote
    /// used for a media edit stays unchanged across all formatting operations.
    func copyText(_ range:Range<Int>) -> String {
        var value = ""
        for i in range {
            let w = words[i]
            let boundaries = w.breaks ?? []
            if i > range.lowerBound {
                if w.paragraph != words[i-1].lastParagraph || boundaries.first(where:{ $0.offset == 0 })?.kind == .line { value += "\n" }
                else if w.space { value += " " }
            }
            var text = w.text
            for point in boundaries.reversed() where point.offset > 0 {
                if let index = ContentBreak.index(point.offset,in:text) { text.insert("\n",at:index) }
            }
            value += text
        }
        return value
    }
}
