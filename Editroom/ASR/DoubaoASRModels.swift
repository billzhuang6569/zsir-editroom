import Foundation

struct DoubaoASRWord: Codable, Equatable {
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
                let utteranceWords = parseWords(utterance["words"] as? [[String: Any]])
                words.append(contentsOf: utteranceWords)
                let text = utterance["text"] as? String ?? utteranceWords.map(\.text).joined()
                let start = milliseconds(utterance["start_time"]) ?? utteranceWords.first?.start ?? 0
                let end = milliseconds(utterance["end_time"]) ?? utteranceWords.last?.end ?? start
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
                  let start = milliseconds(item["start_time"]),
                  let end = milliseconds(item["end_time"]) else { return nil }
            return DoubaoASRWord(start: start, end: max(start, end), text: text,
                                 confidence: (item["confidence"] as? NSNumber)?.doubleValue,
                                 speaker: speaker(item))
        }
    }

    private static func milliseconds(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber else { return nil }
        return n.doubleValue / 1000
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
