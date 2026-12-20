import Foundation

// Small stand-ins keep this check runnable with CommandLineTools. The app's real Project types
// have the same fields used by ZsirProjectAdapter.
enum MediaKind: String { case video, audio, image }
enum ClipKind: String { case video, audio, image, solid, text }
struct Track { var id: UUID; var name: String?; var muted = false; var hidden = false; var locked = false }
struct MediaAsset {
    var id: UUID; var path: String; var relativePath: String?; var name: String; var kind: MediaKind
    var duration: Double; var width: Int; var height: Int; var fps: Double
}
struct Clip {
    var id: UUID; var trackID: UUID; var kind: ClipKind; var assetID: UUID?
    var start: Double; var duration: Double; var sourceStart: Double; var speed: Double
    var freeze: Bool? = nil; var reversed: Bool? = nil; var reversedFrom: Bool? = nil
    var ramp: Bool? = nil; var linkID: UUID? = nil; var transitionIn: Bool? = nil
    var end: Double { start + duration }
    var isReversed: Bool { reversed == true || reversedFrom != nil }
    var isFreeze: Bool { freeze == true }
}
struct MulticamGroup {
    struct Member { var assetID: UUID; var offsetMilliseconds: Int64; var confidence: Double; var status: String }
    var id: UUID; var name: String; var referenceAssetID: UUID; var members: [Member]
}
struct Project {
    var width: Int; var height: Int; var fps: Double
    var videoTracks: [Track]; var audioTracks: [Track]; var clips: [Clip]; var assets: [MediaAsset]
    var multicamGroups: [MulticamGroup]? = nil
}

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fputs("ZSIR ADAPTER SELFTEST FAILED: \(message)\n", stderr); exit(1) }
}

@main
private struct AdapterSelfTest {
    static func main() {
        let trackID = UUID(), assetID = UUID()
        let asset = MediaAsset(id: assetID, path: "/tmp/camera.mov", relativePath: nil, name: "camera.mov",
                               kind: .video, duration: 2.5, width: 1920, height: 1080, fps: 24)
        let clip = Clip(id: UUID(), trackID: trackID, kind: .video, assetID: assetID,
                        start: 0.501, duration: 0.501, sourceStart: 0.5, speed: 1)
        let project = Project(width: 1920, height: 1080, fps: 29.97,
                              videoTracks: [Track(id: trackID, name: nil)], audioTracks: [], clips: [clip], assets: [asset])
        let sidecar = ZsirProjectAdapter.makeSidecar(from: project,
                                                      roomURL: URL(fileURLWithPath: "/tmp/Sample.room"))
        check(sidecar.timeline.frameRate == ZsirFrameRate(numerator: 30000, denominator: 1001), "timeline rate")
        check(sidecar.media[0].frameRate == ZsirFrameRate(numerator: 24), "media rate")
        check(sidecar.media[0].durationFrames == 60, "media duration uses media rate")
        check(sidecar.timeline.clips[0].startFrame == 15, "clip start frame")
        check(sidecar.timeline.clips[0].durationFrames == 15, "clip duration uses rounded end minus start")
        check(sidecar.timeline.clips[0].sourceStartFrame == 12, "source start uses media rate")
        check(sidecar.timeline.clips[0].sourceFrameRate == ZsirFrameRate(numerator: 24), "source frame rate is explicit")

        var invalidFPS = project
        invalidFPS.assets[0].fps = .infinity
        let fallback = ZsirProjectAdapter.makeSidecar(from: invalidFPS,
                                                       roomURL: URL(fileURLWithPath: "/tmp/Sample.room"))
        check(fallback.media[0].frameRate == ZsirFrameRate(numerator: 30), "invalid fps fallback")
        print("ZSIR ADAPTER SELFTEST PASSED")
    }
}
