import AVFoundation
import Foundation

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fputs("SUBTITLE RENDER SELFTEST FAILED: \(message)\n", stderr); exit(1) }
}

@main
private struct SubtitleRenderSelfTest {
    static func main() async throws {
        let cue = ZsirSubtitleCue(id: "cue-1", startMilliseconds: 100, endMilliseconds: 300, text: "你好 zsir",
                                  words: [ZsirSubtitleWord(startMilliseconds: 100, endMilliseconds: 200, text: "你好"),
                                          ZsirSubtitleWord(startMilliseconds: 200, endMilliseconds: 300, text: "zsir")])
        let manifest = ZsirSubtitleOverlayManifest(projectID: "selftest", width: 320, height: 180,
                                                   frameRate: ZsirSubtitleFrameRate(numerator: 24),
                                                   style: ZsirSubtitleStyle(), cues: [cue], durationMilliseconds: 400)
        check(manifest.durationMilliseconds == 400, "duration is part of the render contract")
        check((400 * 24 + 999) / 1000 == 10, "integer frame count rounds up")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zsir-subtitle-render-\(UUID().uuidString).mov")
        let report = try await ZsirSubtitleOverlayRenderer.render(manifest: manifest, to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        check(report.frameCount == 10, "rendered frame count")
        check(report.transparent && report.codec == "prores4444" && report.pixelFormat == "yuva444p12le", "alpha ProRes report")
        check(FileManager.default.fileExists(atPath: url.path), "render file exists")
        // Read an active frame back through AVFoundation and prove that the renderer wrote
        // non-zero alpha pixels. A container-only check would miss a blank subtitle layer.
        let asset = AVURLAsset(url: url)
        let reader = try AVAssetReader(asset: asset)
        let track = try await asset.loadTracks(withMediaType: .video).first!
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(output)
        check(reader.startReading(), "read rendered movie")
        var foundAlpha = false
        var firstFrameAlphaPixels = -1
        var totalPixels = 0
        var activeFrameAlphaPixels = 0
        var frameIndex = 0
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let bytes = base.assumingMemoryBound(to: UInt8.self)
                let count = CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer)
                let alphaPixels = stride(from: 3, to: count, by: 4).reduce(into: 0) { total, index in
                    if bytes[index] > 0 { total += 1 }
                }
                if frameIndex == 0 { firstFrameAlphaPixels = alphaPixels }
                if alphaPixels > 0 { foundAlpha = true; activeFrameAlphaPixels = max(activeFrameAlphaPixels, alphaPixels) }
                totalPixels = count / 4
            }
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
            frameIndex += 1
        }
        check(firstFrameAlphaPixels == 0, "a frame before the first cue remains fully transparent")
        check(foundAlpha, "active subtitle frame contains alpha pixels")
        check(activeFrameAlphaPixels < totalPixels / 2, "transparent background remains the majority of active frame")
        print("SUBTITLE RENDER SELFTEST PASSED")
    }
}
