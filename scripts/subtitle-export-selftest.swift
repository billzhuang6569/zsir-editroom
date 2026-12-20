import Foundation

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fputs("SUBTITLE EXPORT SELFTEST FAILED: \(message)\n", stderr); exit(1) }
}

@main
private struct SubtitleExportSelfTest {
    static func main() throws {
        let cues = [
            ZsirSubtitleCue(id: "b", startMilliseconds: 1_250, endMilliseconds: 2_000, text: "第二句"),
            ZsirSubtitleCue(id: "a", startMilliseconds: 0, endMilliseconds: 1_200, text: "第一句")
        ]
        let manifest = ZsirSubtitleOverlayManifest(projectID: "project-1", width: 1920, height: 1080,
                                                   frameRate: ZsirSubtitleFrameRate.from(23.976), style: ZsirSubtitleStyle(), cues: cues)
        let srt = ZsirSubtitleExport.srt(cues)
        check(srt.contains("00:00:00,000 --> 00:00:01,200"), "SRT millisecond timestamp")
        check(srt.range(of: "第一句")!.lowerBound < srt.range(of: "第二句")!.lowerBound, "SRT deterministic order")
        let ass = ZsirSubtitleExport.ass(manifest)
        check(ass.contains("PlayResX: 1920") && ass.contains("Dialogue: 0,0:00:00.00,0:00:01.20"), "ASS contract")
        check(ass.contains("Alignment, MarginL") && ass.contains("\\pos(960,842)"), "ASS position maps from top-left caption coordinates")
        let data = try ZsirSubtitleExport.manifestData(manifest)
        let json = String(data: data, encoding: .utf8)!
        check(json.contains("zsir.subtitle-overlay.v1") && json.contains("prores4444"), "manifest schema and alpha codec")
        check(manifest.frameRate.numerator == 24_000 && manifest.frameRate.denominator == 1_001, "rational frame rate")
        print("SUBTITLE EXPORT SELFTEST PASSED")
    }
}
