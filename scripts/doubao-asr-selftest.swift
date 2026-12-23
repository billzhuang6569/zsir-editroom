import Foundation

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fputs("DOUBAO ASR SELFTEST FAILED: \(message)\n", stderr); exit(1) }
}

@main
private struct DoubaoASRSelfTest {
    static func main() throws {
        let payload = #"{"result":[{"text":"你好世界","utterances":[{"text":"你好世界","start_time":120,"end_time":980,"words":[{"text":"你","start_time":120,"end_time":300,"confidence":0.99,"additions":{"speaker":"spk_1"}},{"text":"好","start_time":300,"end_time":500},{"text":"世界","start_time":500,"end_time":980}]}]}],"language":"zh-CN","X-Api-Status-Code":"20000000"}"#
        let transcript = try DoubaoASRResponseParser.parse(Data(payload.utf8))
        check(transcript.text == "你好世界", "text")
        check(transcript.language == "zh-CN", "language")
        check(transcript.utterances.count == 1 && transcript.words.count == 3, "utterances and words")
        check(transcript.words[0].start == 0.12 && transcript.words[0].end == 0.3, "milliseconds to seconds")
        check(transcript.words[0].speaker == "spk_1", "speaker additions")
        let objectPayload = #"{"result":{"text":"对象结果","words":[{"text":"对象","start_time":0,"end_time":250},{"text":"结果","start_time":250,"end_time":500},{"text":"丢弃","end_time":700}]},"language":"zh-CN"}"#
        let objectTranscript = try DoubaoASRResponseParser.parse(Data(objectPayload.utf8))
        check(objectTranscript.text == "对象结果" && objectTranscript.words.count == 2, "object result and missing time handling")
        print("DOUBAO ASR SELFTEST PASSED")
    }
}
