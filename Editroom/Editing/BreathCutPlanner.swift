import Foundation

struct ZsirSpeechWord: Equatable, Hashable {
    let startMilliseconds: Int64
    let endMilliseconds: Int64
    let text: String
}

struct ZsirBreathCut: Codable, Equatable, Hashable {
    let startMilliseconds: Int64
    let endMilliseconds: Int64
    let kind: String
    let reason: String
    let confidence: Double

    var durationMilliseconds: Int64 { endMilliseconds - startMilliseconds }
}

enum ZsirBreathCutPlanner {
    static let defaultFillers: Set<String> = ["嗯", "呃", "啊", "那个", "就是", "um", "uh", "erm", "like"]

    /// Finds short, reviewable edits. It leaves a small amount of natural room around a pause and
    /// never suggests a cut across a word. All returned times are integer milliseconds.
    static func candidates(words: [ZsirSpeechWord], durationMilliseconds: Int64,
                           minimumPauseMilliseconds: Int64 = 450,
                           keepMilliseconds: Int64 = 100,
                           maximumRemovalMilliseconds: Int64 = 1_800,
                           fillers: Set<String> = defaultFillers) -> [ZsirBreathCut] {
        let sorted = words.filter { $0.endMilliseconds > $0.startMilliseconds }.sorted { $0.startMilliseconds < $1.startMilliseconds }
        guard !sorted.isEmpty else { return [] }
        var raw: [ZsirBreathCut] = []
        for word in sorted {
            let normalized = word.text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            guard fillers.contains(normalized), word.endMilliseconds - word.startMilliseconds <= maximumRemovalMilliseconds else { continue }
            raw.append(ZsirBreathCut(startMilliseconds: word.startMilliseconds, endMilliseconds: word.endMilliseconds,
                                     kind: "filler", reason: "填充词“(word.text)”", confidence: 0.88))
        }
        for pair in zip(sorted, sorted.dropFirst()) {
            let gap = pair.1.startMilliseconds - pair.0.endMilliseconds
            guard gap >= minimumPauseMilliseconds else { continue }
            let start = pair.0.endMilliseconds + keepMilliseconds
            let end = pair.1.startMilliseconds - keepMilliseconds
            guard end > start, end - start <= maximumRemovalMilliseconds else { continue }
            let kind = gap >= 1_200 ? "long_pause" : "breath"
            let confidence = min(0.94, 0.62 + Double(min(gap, 1_800) - minimumPauseMilliseconds) / 4_000)
            raw.append(ZsirBreathCut(startMilliseconds: start, endMilliseconds: end, kind: kind,
                                     reason: kind == "breath" ? "句间气口，保留前后自然间隔" : "较长停顿，建议人工确认", confidence: confidence))
        }
        var merged: [ZsirBreathCut] = []
        for item in raw.sorted(by: { $0.startMilliseconds < $1.startMilliseconds }) {
            let start = max(0, item.startMilliseconds)
            let end = min(max(start, durationMilliseconds), item.endMilliseconds)
            guard end > start else { continue }
            if let last = merged.last, item.startMilliseconds <= last.endMilliseconds + 80 {
                merged[merged.count - 1] = ZsirBreathCut(startMilliseconds: last.startMilliseconds,
                                                         endMilliseconds: max(last.endMilliseconds, end), kind: last.kind,
                                                         reason: last.reason, confidence: min(last.confidence, item.confidence))
            } else {
                merged.append(ZsirBreathCut(startMilliseconds: start, endMilliseconds: end, kind: item.kind,
                                           reason: item.reason, confidence: item.confidence))
            }
        }
        return merged
    }
}
