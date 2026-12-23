import Foundation

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fputs("NLE READBACK SELFTEST FAILED: \(message)\n", stderr); exit(1) }
}

@main
private struct NLEReadbackSelfTest {
    static func main() throws {
        let expected = [
            ZsirHandoffClipSnapshot(id: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa", startFrame: 0, endFrame: 30, lossFlags: []),
            ZsirHandoffClipSnapshot(id: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb", startFrame: 30, endFrame: 60, lossFlags: []),
            ZsirHandoffClipSnapshot(id: "cccccccc-cccc-cccc-cccc-cccccccccccc", startFrame: 60, endFrame: 90, lossFlags: []),
            ZsirHandoffClipSnapshot(id: "dddddddd-dddd-dddd-dddd-dddddddddddd", startFrame: 0, endFrame: 30, lossFlags: [])
        ]
        let expectedInterchange = Array(expected.prefix(3))
        let fcp = Data("""
        <?xml version="1.0"?><fcpxml version="1.11"><resources/><library><event><project>
        <sequence><spine><asset-clip ref="r1" offset="0s" start="10s" duration="1s"><note>zsir.clip_id=aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa</note>
          <title lane="1" ref="rTitle" offset="10s" start="0s" duration="1s"><note>zsir.clip_id=dddddddd-dddd-dddd-dddd-dddddddddddd</note></title>
        </asset-clip>
        <asset-clip ref="r1" offset="1s" start="1s" duration="1s"><note>zsir.clip_id=bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb</note></asset-clip>
        <title ref="rTitle" offset="2s" start="0s" duration="1s"><note>zsir.clip_id=cccccccc-cccc-cccc-cccc-cccccccccccc</note></title></spine></sequence>
        </project></event></library></fcpxml>
        """.utf8)
        let fcpReport = try ZsirNLEReadbackVerifier.verify(profile: .finalCutPro, data: fcp,
            expected: expected, frameRate: ZsirFrameRate(numerator: 30))
        check(fcpReport.status == "ready", "FCPXML should read back cleanly")
        check(fcpReport.observedClipCount == 4, "FCPXML clip count")

        var withSource = expected
        withSource[0].sourceStartFrame = 300
        withSource[0].sourceEndFrame = 330
        let shifted = String(decoding: fcp, as: UTF8.self).replacingOccurrences(of: "start=\"10s\"", with: "start=\"11s\"")
        let bad = try ZsirNLEReadbackVerifier.verify(profile: .finalCutPro, data: Data(shifted.utf8),
            expected: withSource, frameRate: ZsirFrameRate(numerator: 30))
        check(bad.status == "needs_review" && bad.sourceMismatchClipIDs == [expected[0].id], "shifted source")
        let missing = String(decoding: fcp, as: UTF8.self).replacingOccurrences(of: "duration=\"1s\"", with: "")
        let incomplete = try ZsirNLEReadbackVerifier.verify(profile: .finalCutPro, data: Data(missing.utf8),
            expected: expected, frameRate: ZsirFrameRate(numerator: 30))
        check(incomplete.status != "ready", "no duration must not pass")

        let otioObject: [String: Any] = [
            "OTIO_SCHEMA": "Timeline.1", "tracks": ["OTIO_SCHEMA": "Stack.1", "children": [[
                "OTIO_SCHEMA": "Track.1", "children": [
                    ["OTIO_SCHEMA": "Clip.2", "metadata": ["zsir": ["clip_id": "clip_\(expected[0].id)", "timeline_start_frame": 0, "timeline_duration_frames": 30]],
                     "source_range": ["start_time": ["value": 0, "rate": 30], "duration": ["value": 30, "rate": 30]]],
                    ["OTIO_SCHEMA": "Clip.2", "metadata": ["zsir": ["clip_id": "clip_\(expected[1].id)", "timeline_start_frame": 30, "timeline_duration_frames": 30]],
                     "source_range": ["start_time": ["value": 0, "rate": 30], "duration": ["value": 30, "rate": 30]]],
                    ["OTIO_SCHEMA": "Clip.2", "metadata": ["zsir": ["clip_id": "clip_\(expected[2].id)", "timeline_start_frame": 60, "timeline_duration_frames": 30]],
                     "source_range": ["start_time": ["value": 0, "rate": 30], "duration": ["value": 30, "rate": 30]]]
                ]
            ]]]
        ]
        let otio = try JSONSerialization.data(withJSONObject: otioObject)
        let otioReport = try ZsirNLEReadbackVerifier.verify(profile: .davinciResolve, data: otio,
            expected: expectedInterchange, frameRate: ZsirFrameRate(numerator: 30))
        check(otioReport.status == "ready", "OTIO should read back cleanly")

        let xmeml = Data("""
        <?xml version="1.0"?><xmeml version="5"><sequence><media><video><track>
        <clipitem id="clip_aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"><start>0</start><end>30</end><in>0</in><out>30</out></clipitem>
        <clipitem id="clip_bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"><start>30</start><end>58</end><in>0</in><out>29</out><comments><lognote>zsir clip bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb project p</lognote></comments></clipitem>
        <clipitem id="clip_cccccccc-cccc-cccc-cccc-cccccccccccc"><start>60</start><end>90</end><in>0</in><out>30</out></clipitem>
        </track></video></media></sequence></xmeml>
        """.utf8)
        let xmlReport = try ZsirNLEReadbackVerifier.verify(profile: .premierePro, data: xmeml,
            expected: expectedInterchange, frameRate: ZsirFrameRate(numerator: 30))
        check(xmlReport.status == "needs_review", "timing mismatch should require review")
        check(xmlReport.timingMismatches.count == 1, "one timing mismatch")
        let duplicate = String(decoding: xmeml, as: UTF8.self).replacingOccurrences(of: "</track>",
            with: "<clipitem id=\"clip_\(expected[0].id)\"><start>0</start><end>30</end></clipitem></track>")
        let duplicates = try ZsirNLEReadbackVerifier.verify(profile: .premierePro, data: Data(duplicate.utf8),
            expected: expectedInterchange, frameRate: ZsirFrameRate(numerator: 30))
        check(duplicates.observedClipCount == 4 && duplicates.warnings.count > xmlReport.warnings.count, "duplicate id")
        print("NLE READBACK SELFTEST PASSED")
    }
}
