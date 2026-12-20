import Foundation

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        fputs("ZSIR SIDECAR SELFTEST FAILED: \(message)\n", stderr)
        exit(1)
    }
}

@main
private struct SidecarSelfTest {
    static func main() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("zsir-sidecar-selftest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let room = root.appendingPathComponent("Sample.room")
        let sidecarURL = ZsirSidecarStore.sidecarURL(for: room)
        check(sidecarURL.lastPathComponent == "Sample.zsir.json", "sidecar filename")

        let rate = ZsirFrameRate(numerator: 30000, denominator: 1001)
        let timeline = ZsirTimeline(id: "tl_test", width: 1920, height: 1080, frameRate: rate, tracks: [], clips: [])
        let projectID = UUID().uuidString
        let group = ZsirMulticamGroup(id: "mc_test", name: "Four cameras", referenceAssetID: "med_ref",
                                      members: [ZsirMulticamGroup.Member(assetID: "med_ref", offsetMilliseconds: 0, confidence: 1, status: "reference")])
        let sidecar = ZsirSidecar(projectID: projectID, roomFile: room.lastPathComponent, timeline: timeline,
                                  multicamGroups: [group])
        try ZsirSidecarStore.write(sidecar, to: sidecarURL)
        let roundTrip = try ZsirSidecarStore.read(from: sidecarURL)
        check(roundTrip == sidecar, "round trip")
        check(roundTrip.multicamGroups?.first?.name == "Four cameras", "multicam group round trip")

        var changed = sidecar
        changed.timeline.width = 3840
        try ZsirSidecarStore.write(changed, to: sidecarURL)
        let replaced = try ZsirSidecarStore.read(from: sidecarURL)
        check(replaced.timeline.width == 3840, "replacement write")
        let bytes = try Data(contentsOf: sidecarURL)
        try ZsirSidecarStore.write(changed, to: sidecarURL)
        let repeatedBytes = try Data(contentsOf: sidecarURL)
        check(repeatedBytes == bytes, "deterministic bytes")
        let temporaryFiles = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(".Sample.zsir.json.") }
        check(temporaryFiles.isEmpty, "temporary file cleanup")

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var invalidSchema = String(data: try encoder.encode(sidecar), encoding: .utf8)!
        invalidSchema = invalidSchema.replacingOccurrences(of: "\"schema\":\"zsir-editroom/sidecar\"", with: "\"schema\":\"wrong\"")
        try invalidSchema.data(using: .utf8)!.write(to: sidecarURL)
        do {
            _ = try ZsirSidecarStore.read(from: sidecarURL)
            check(false, "invalid schema rejected")
        } catch ZsirSidecarError.invalidSchema { }

        let invalidRate = invalidSchema.replacingOccurrences(of: "\"schema\":\"wrong\"", with: "\"schema\":\"zsir-editroom/sidecar\"")
            .replacingOccurrences(of: "\"numerator\":30000", with: "\"numerator\":0")
        try invalidRate.data(using: .utf8)!.write(to: sidecarURL)
        do {
            _ = try ZsirSidecarStore.read(from: sidecarURL)
            check(false, "invalid frame rate rejected")
        } catch { }

        print("ZSIR SIDECAR SELFTEST PASSED")
    }
}
