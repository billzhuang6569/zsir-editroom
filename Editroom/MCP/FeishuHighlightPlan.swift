import Foundation

/// A piece of text the editor marked in a Feishu transcript. The parser accepts the plain-text forms
/// that lark-cli can return without depending on the CLI or Feishu SDK at runtime.
struct FeishuHighlight: Equatable {
    let index: Int
    let text: String
    let color: String?
    let comment: String?
}

enum FeishuHighlightParser {
    /// Parses `==marked text==` and `<mark>marked text</mark>` while keeping unmarked transcript text out.
    static func markdown(_ source: String) -> [FeishuHighlight] {
        let pattern = #"==(.+?)==|<mark(?:\s[^>]*)?>(.+?)</mark>|<span[^>]*background-color[^>]*>(.+?)</span>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        let ns = source as NSString
        return regex.matches(in: source, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            for group in 1..<match.numberOfRanges {
                if let range = Range(match.range(at: group), in: source) {
                    let text = cleanMarkup(String(source[range]))
                    if !text.isEmpty { return FeishuHighlight(index: 0, text: text, color: nil, comment: nil) }
                }
            }
            return nil
        }.enumerated().map { FeishuHighlight(index: $0.offset, text: $0.element.text,
                                              color: $0.element.color, comment: $0.element.comment) }
    }

    /// Parses a lark-cli JSON export. It accepts either an array of blocks or an object with `blocks`.
    /// A block is highlighted when `highlighted: true`, `highlight: true`, or a mark named `highlight` exists.
    static func json(_ data: Data) -> [FeishuHighlight] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var runs: [(text: String, highlighted: Bool, color: String?, comment: String?)] = []
        collect(root, into: &runs)
        var output: [FeishuHighlight] = []
        var previousWasHighlight = false
        for run in runs {
            guard run.highlighted else { previousWasHighlight = false; continue }
            let text = cleanMarkup(run.text)
            guard !text.isEmpty else { previousWasHighlight = false; continue }
            if previousWasHighlight, let last = output.last, last.comment == run.comment, last.color == run.color {
                output[output.count - 1] = FeishuHighlight(index: last.index, text: last.text + text,
                                                            color: last.color, comment: last.comment)
            } else {
                output.append(FeishuHighlight(index: output.count, text: text, color: run.color, comment: run.comment))
            }
            previousWasHighlight = true
        }
        return output.enumerated().map { FeishuHighlight(index: $0.offset, text: $0.element.text,
                                                          color: $0.element.color, comment: $0.element.comment) }
    }

    static func parse(_ source: String, format: String? = nil) -> [FeishuHighlight] {
        if format?.lowercased() == "json", let data = source.data(using: .utf8) { return json(data) }
        if let data = source.data(using: .utf8), let value = try? JSONSerialization.jsonObject(with: data), value is [Any] || value is [String: Any] {
            return json(data)
        }
        return markdown(source)
    }

    private static func collect(_ value: Any, into output: inout [(text: String, highlighted: Bool, color: String?, comment: String?)]) {
        if let list = value as? [Any] {
            for item in list { collect(item, into: &output) }
            return
        }
        guard let object = value as? [String: Any] else { return }
        if let run = object["text_run"] as? [String: Any], let content = run["content"] as? String {
            let style = run["text_element_style"] as? [String: Any] ?? [:]
            let color = (style["background_color"] as? String) ?? (style["backgroundColor"] as? String)
            let comment = (run["comment_ids"] as? [String])?.joined(separator: ",")
                ?? (run["comment"] as? String)
            output.append((content, isHighlighted(style), color, comment))
            return
        }
        if let content = object["content"] as? String {
            output.append((content, isHighlighted(object), object["color"] as? String, object["comment"] as? String))
        }
        // Feishu keeps document order in arrays. A block separator prevents two adjacent highlighted
        // paragraphs from becoming one transcript phrase while preserving adjacent runs in one block.
        for key in ["blocks", "children", "elements", "text", "items", "data"] {
            if key == "blocks", let blocks = object[key] as? [Any] {
                for (index, block) in blocks.enumerated() {
                    if index > 0 { output.append(("\n", false, nil, nil)) }
                    collect(block, into: &output)
                }
            } else if let child = object[key] { collect(child, into: &output) }
        }
    }

    private static func isHighlighted(_ object: [String: Any]) -> Bool {
        if object["highlighted"] as? Bool == true || object["highlight"] as? Bool == true { return true }
        if isHighlightValue(object["background_color"]) || isHighlightValue(object["backgroundColor"]) || isHighlightValue(object["highlight_color"]) { return true }
        for key in ["style", "text_style", "textStyle"] {
            if let style = object[key] as? [String: Any],
               style["highlighted"] as? Bool == true || style["highlight"] as? Bool == true ||
               isHighlightValue(style["background_color"]) || isHighlightValue(style["backgroundColor"]) || isHighlightValue(style["highlight_color"]) {
                return true
            }
        }
        if let marks = object["marks"] as? [Any] {
            for mark in marks {
                if let name = mark as? String, name.lowercased().contains("highlight") { return true }
                if let dict = mark as? [String: Any],
                   ((dict["type"] as? String)?.lowercased().contains("highlight") == true ||
                    (dict["name"] as? String)?.lowercased().contains("highlight") == true) { return true }
            }
        }
        return false
    }

    private static func isHighlightValue(_ value: Any?) -> Bool {
        guard let value, !(value is NSNull) else { return false }
        if let number = value as? NSNumber { return number.doubleValue != 0 }
        if let string = value as? String { return !string.isEmpty && string.lowercased() != "none" && string != "transparent" }
        return true
    }

    private static func cleanMarkup(_ value: String) -> String {
        var text = value.replacingOccurrences(of: "’", with: "'")
        if let regex = try? NSRegularExpression(pattern: #"<[^>]+>"#, options: [.dotMatchesLineSeparators]) {
            let range = NSRange(location: 0, length: (text as NSString).length)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }
        let entities = ["&amp;": "&", "&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'"]
        for (entity, replacement) in entities { text = text.replacingOccurrences(of: entity, with: replacement) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct FeishuTranscriptWord: Equatable {
    let start: Double
    let end: Double
    let text: String
}

struct FeishuHighlightMatch: Equatable {
    let highlight: FeishuHighlight
    let start: Double
    let end: Double
    let context: String
    let confidence: Double
    let candidateCount: Int
}

struct FeishuCutPlan: Equatable {
    let matches: [FeishuHighlightMatch]
    let unmatched: [FeishuHighlight]
}

enum FeishuHighlightMatcher {
    private struct Token {
        let value: String
        let start: Double
        let end: Double
        let wordIndex: Int
    }

    static func match(_ highlights: [FeishuHighlight], words: [FeishuTranscriptWord]) -> FeishuCutPlan {
        let tokens = words.enumerated().flatMap { index, word in
            tokenize(word.text).map { Token(value: $0, start: word.start, end: word.end, wordIndex: index) }
        }
        var matches: [FeishuHighlightMatch] = []
        var unmatched: [FeishuHighlight] = []
        var cursor = 0
        for highlight in highlights {
            let wanted = tokenize(highlight.text)
            guard !wanted.isEmpty, wanted.count <= tokens.count else { unmatched.append(highlight); continue }
            let candidates = (0...(tokens.count - wanted.count)).filter { i in
                tokens[i..<(i + wanted.count)].map(\.value) == wanted
            }
            var found: Int?
            if cursor <= tokens.count - wanted.count {
                for i in cursor...(tokens.count - wanted.count) where tokens[i..<(i + wanted.count)].map(\.value) == wanted {
                    found = i
                    break
                }
            }
            if found == nil {
                for i in 0...(tokens.count - wanted.count) where tokens[i..<(i + wanted.count)].map(\.value) == wanted {
                    found = i
                    break
                }
            }
            guard let startIndex = found else { unmatched.append(highlight); continue }
            let endIndex = startIndex + wanted.count - 1
            let fromWord = tokens[startIndex].wordIndex
            let toWord = tokens[endIndex].wordIndex
            let contextFrom = max(0, fromWord - 3)
            let contextTo = min(words.count, toWord + 4)
            let context = words[contextFrom..<contextTo].map(\.text).joined(separator: " ")
            matches.append(FeishuHighlightMatch(highlight: highlight, start: tokens[startIndex].start,
                                                end: tokens[endIndex].end, context: context,
                                                confidence: candidates.count == 1 ? 1 : 0.7,
                                                candidateCount: candidates.count))
            cursor = endIndex + 1
        }
        return FeishuCutPlan(matches: matches, unmatched: unmatched)
    }

    /// Keeps English words intact and splits CJK characters individually so highlighted Chinese sentences
    /// can align to word-level ASR output even when punctuation differs.
    static func tokenize(_ value: String) -> [String] {
        let value = value.precomposedStringWithCompatibilityMapping.replacingOccurrences(of: "’", with: "'")
        var result: [String] = []
        var latin = ""
        func flush() { if !latin.isEmpty { result.append(latin.lowercased()); latin = "" } }
        for character in value {
            if character.isLetter && character.unicodeScalars.allSatisfy({ $0.value < 128 }) || character.isNumber && character.unicodeScalars.allSatisfy({ $0.value < 128 }) || character == "'" {
                latin.append(character)
            } else if character.isLetter || character.isNumber {
                flush()
                result.append(String(character).lowercased())
            } else {
                flush()
            }
        }
        flush()
        return result
    }
}
