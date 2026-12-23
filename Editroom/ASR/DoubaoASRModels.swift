import Foundation

struct DoubaoASRWord: Codable, Hashable {
    let start: Double
    let end: Double
    let text: String
    let confidence: Double?
    let speaker: String?
}

struct DoubaoASRUtterance: Codable, Equatable {
    let start: Double
    let end: Double
    let text: String
    let words: [DoubaoASRWord]
    let speaker: String?
}

struct DoubaoTranscript: Codable, Equatable {
    let text: String
    let language: String?
    let utterances: [DoubaoASRUtterance]
    let words: [DoubaoASRWord]
    let rawStatus: String?

    /// Converts the provider response into the transcript shape used by captions,
    /// while dropping malformed tokens that could otherwise hold a caption on screen
    /// for the rest of the clip.
    var nativeTranscript: Transcript {
        // Punctuation often exists only in the utterance text. Transfer just
        // boundary marks after an exact, ordered match. Never import unseen words.
        var punctuation:[DoubaoASRWord:String] = [:]
        for utterance in utterances {
            let script = Array(utterance.text.filter { !$0.isWhitespace })
            var at = 0, matches = true, found = [DoubaoASRWord:String]()
            for word in utterance.words {
                let token = word.text.filter { !$0.isWhitespace }
                guard at+token.count <= script.count,
                      String(script[at..<(at+token.count)]).lowercased() == token.lowercased() else { matches = false;break }
                at += token.count
                let start = at
                while at < script.count && "。！？，、；：,.!?;:…".contains(script[at]) { at += 1 }
                if at > start { found[word] = String(script[start..<at]) }
            }
            if matches && at == script.count { punctuation.merge(found,uniquingKeysWith:{ _,next in next }) }
            else if let last = utterance.words.last,let trailing = Self.trailingPunctuation(in:utterance.text) {
                punctuation[last] = trailing
            }
        }
        let cleaned = words
            .sorted { ($0.start, $0.end) < ($1.start, $1.end) }
            .compactMap { word -> Transcript.Word? in
                var text = CaptionText.normalize(word.text)
                if let punctuation = punctuation[word],
                   !text.hasSuffix(punctuation) {
                    text += punctuation
                }
                guard !text.isEmpty, word.start.isFinite, word.end.isFinite, word.start >= 0, word.end > word.start else { return nil }
                let start = max(0, word.start)
                let end = min(max(word.end, start + 0.02), start + 8)
                guard end > start else { return nil }
                return Transcript.Word(start:start,end:end,text:text,speaker:word.speaker,confidence:word.confidence)
            }
        // A malformed provider response can contain many tokens with the same near-zero time.
        // Treat it as a failed recognition instead of creating hundreds of captions at 00:00.
        let hasUsableTimeline = cleaned.count <= 1 || cleaned.contains { $0.end > 0.2 }
        return Transcript(words: hasUsableTimeline ? cleaned : [], language: language ?? "zh-CN")
    }

    private static func trailingPunctuation(in value: String) -> String? {
        let punctuation = CharacterSet(charactersIn: "，。！？；：、,.!?;:…")
        var result = ""
        for character in value.reversed() {
            guard let scalar = character.unicodeScalars.first, punctuation.contains(scalar) else { break }
            result.insert(character, at: result.startIndex)
        }
        return result.isEmpty ? nil : result
    }
}

enum DoubaoASRParseError: LocalizedError {
    case invalidJSON
    case missingResult

    var errorDescription: String? {
        switch self {
        case .invalidJSON: return "豆包语音返回了无法解析的 JSON。"
        case .missingResult: return "豆包语音返回中没有识别结果。"
        }
    }
}

enum DoubaoASRResponseParser {
    /// Parses the recording-file query response without making assumptions about optional additions.
    static func parse(_ data: Data) throws -> DoubaoTranscript {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DoubaoASRParseError.invalidJSON
        }
        let result: [[String: Any]]
        if let list = root["result"] as? [[String: Any]] {
            result = list
        } else if let object = root["result"] as? [String: Any] {
            result = [object]
        } else {
            result = []
        }
        guard !result.isEmpty else { throw DoubaoASRParseError.missingResult }
        var utterances: [DoubaoASRUtterance] = []
        var words: [DoubaoASRWord] = []
        var textParts: [String] = []
        for item in result {
            if let value = item["text"] as? String, !value.isEmpty { textParts.append(value) }
            let itemUtterances = item["utterances"] as? [[String: Any]] ?? []
            if itemUtterances.isEmpty {
                words.append(contentsOf: parseWords(item["words"] as? [[String: Any]]))
            }
            for utterance in itemUtterances {
                let utteranceWords = parseWords(utterance["words"] as? [[String: Any]]).map { w in
                    DoubaoASRWord(start:w.start,end:w.end,text:w.text,confidence:w.confidence,speaker:w.speaker ?? speaker(utterance))
                }
                words.append(contentsOf: utteranceWords)
                let text = utterance["text"] as? String ?? utteranceWords.map(\.text).joined()
                let start = timeValue(utterance, keys: ["start_time", "startTime", "start"]) ?? utteranceWords.first?.start ?? 0
                let end = timeValue(utterance, keys: ["end_time", "endTime", "end"]) ?? utteranceWords.last?.end ?? start
                utterances.append(DoubaoASRUtterance(start: start, end: end, text: text,
                                                     words: utteranceWords, speaker: speaker(utterance)))
            }
        }
        if words.isEmpty { words = utterances.flatMap(\.words) }
        guard !textParts.isEmpty || !utterances.isEmpty || !words.isEmpty else { throw DoubaoASRParseError.missingResult }
        return DoubaoTranscript(text: textParts.joined(separator: " "), language: root["language"] as? String,
                                utterances: utterances, words: words,
                                rawStatus: root["X-Api-Status-Code"] as? String)
    }

    private static func parseWords(_ raw: [[String: Any]]?) -> [DoubaoASRWord] {
        (raw ?? []).compactMap { item in
            guard let text = item["text"] as? String,
                  let start = timeValue(item, keys: ["start_time", "startTime", "start"]),
                  let end = timeValue(item, keys: ["end_time", "endTime", "end"]) else { return nil }
            return DoubaoASRWord(start: start, end: max(start, end), text: text,
                                 confidence: (item["confidence"] as? NSNumber)?.doubleValue,
                                 speaker: speaker(item))
        }
    }

    private static func milliseconds(_ value: Any?) -> Double? {
        if let n = value as? NSNumber { return n.doubleValue / 1000 }
        if let s = value as? String, let n = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) { return n / 1000 }
        return nil
    }

    private static func timeValue(_ object: [String: Any], keys: [String]) -> Double? {
        for key in keys where object[key] != nil {
            if let value = milliseconds(object[key]) { return value }
        }
        return nil
    }

    private static func speaker(_ value: [String: Any]) -> String? {
        if let direct = value["speaker"] as? String { return direct }
        if let direct = value["speaker"] as? NSNumber { return direct.stringValue }
        if let additions = value["additions"] as? [String: Any] {
            if let speaker = additions["speaker"] as? String { return speaker }
            if let speaker = additions["speaker"] as? NSNumber { return speaker.stringValue }
        }
        return nil
    }
}
