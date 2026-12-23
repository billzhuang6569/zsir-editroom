import Foundation

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fputs("BREATH CUT SELFTEST FAILED: \(message)\n", stderr); exit(1) }
}

@main
private struct BreathCutSelfTest {
    static func main() {
        let words = [
            ZsirSpeechWord(startMilliseconds: 0, endMilliseconds: 300, text: "我们"),
            ZsirSpeechWord(startMilliseconds: 900, endMilliseconds: 1_200, text: "开始"),
            ZsirSpeechWord(startMilliseconds: 1_250, endMilliseconds: 1_450, text: "嗯"),
            ZsirSpeechWord(startMilliseconds: 1_500, endMilliseconds: 1_900, text: "剪辑")
        ]
        let cuts = ZsirBreathCutPlanner.candidates(words: words, durationMilliseconds: 3_000)
        check(cuts.count == 2, "pause and filler candidates")
        check(cuts[0].kind == "breath" && cuts[0].startMilliseconds == 400 && cuts[0].endMilliseconds == 800, "natural pause padding")
        check(cuts[1].kind == "filler" && cuts[1].startMilliseconds == 1_250, "filler classification")
        check(cuts[1].reason.contains("嗯"), "filler reason includes recognized word")
        let splitChinese = [
            ZsirSpeechWord(startMilliseconds: 0, endMilliseconds: 120, text: "那"),
            ZsirSpeechWord(startMilliseconds: 130, endMilliseconds: 260, text: "个")
        ]
        let splitCuts = ZsirBreathCutPlanner.candidates(words: splitChinese, durationMilliseconds: 500)
        check(splitCuts.count == 1 && splitCuts[0].kind == "filler", "split Chinese filler phrase")
        check(cuts.allSatisfy { $0.endMilliseconds > $0.startMilliseconds }, "positive ranges")
        print("BREATH CUT SELFTEST PASSED")
    }
}
