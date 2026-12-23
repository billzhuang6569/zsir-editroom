import Foundation

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fputs("FEISHU HIGHLIGHT SELFTEST FAILED: \(message)\n", stderr); exit(1) }
}

@main
private struct FeishuHighlightSelfTest {
    static func main() {
        let markdown = "保留 ==第一段 观点==，然后 <mark>第二段</mark>。"
        let marks = FeishuHighlightParser.parse(markdown)
        check(marks.map(\.text) == ["第一段 观点", "第二段"], "markdown and mark parsing")
        check(FeishuHighlightParser.parse("<mark><b>结论 &amp; 复盘</b></mark>").map(\.text) == ["结论 & 复盘"], "nested markup and entities")

        let json = #"{"blocks":[{"text":{"elements":[{"text_run":{"content":"先说","text_element_style":{"background_color":5}}},{"text_run":{"content":"开场","text_element_style":{"background_color":5}}},{"text_run":{"content":"忽略这句"}},{"text_run":{"content":"结论","text_element_style":{"background_color":null}}}]}},{"text":{"elements":[{"text_run":{"content":"收尾","text_element_style":{"highlighted":true}}}]}}]}"#
        let jsonMarks = FeishuHighlightParser.parse(json, format: "json")
        check(jsonMarks.map(\.text) == ["先说开场", "收尾"], "lark json parsing")
        let blocks = #"{"blocks":[{"text":{"elements":[{"text_run":{"content":"第一" ,"text_element_style":{"highlighted":true}}}]}},{"text":{"elements":[{"text_run":{"content":"第二" ,"text_element_style":{"highlighted":true}}}]}}]}"#
        check(FeishuHighlightParser.parse(blocks, format: "json").map(\.text) == ["第一", "第二"], "adjacent highlighted paragraphs stay separate")
        check(FeishuHighlightParser.parse("<mark>第一行\n第二行</mark>").map(\.text) == ["第一行\n第二行"], "multiline markdown highlight")

        let words = [
            FeishuTranscriptWord(start: 0, end: 0.4, text: "第一段"),
            FeishuTranscriptWord(start: 0.4, end: 0.8, text: "观点"),
            FeishuTranscriptWord(start: 1, end: 1.4, text: "结论"),
        ]
        let plan = FeishuHighlightMatcher.match(marks, words: words)
        check(plan.matches.count == 1 && plan.unmatched.count == 1, "partial matching")
        check(plan.matches[0].start == 0 && plan.matches[0].end == 0.8, "word time range")
        check(plan.matches[0].candidateCount == 1 && plan.matches[0].confidence == 1, "candidate confidence")
        check(FeishuHighlightMatcher.tokenize("你好，世界") == ["你", "好", "世", "界"], "CJK tokenization")
        print("FEISHU HIGHLIGHT SELFTEST PASSED")
    }
}
