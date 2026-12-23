import Foundation

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        fputs("MEDIA FRAME REQUEST SELFTEST FAILED: \(message)\n", stderr)
        exit(1)
    }
}

@main
private struct MediaFrameRequestSelfTest {
    static func main() {
        check(FrameRequest.times(duration: 10, frames: 99).count == 12, "frame count is capped")
        check(FrameRequest.times(duration: 10, frames: 4) == [1.25, 3.75, 6.25, 8.75], "generated times")
        check(FrameRequest.times(duration: 10, explicit: [-1, 4, .infinity, 12, 2]) == [0, 2, 4, 9.95], "explicit times are finite, clamped and sorted")
        check(FrameRequest.times(duration: .nan, frames: 2).isEmpty, "invalid duration is rejected")
        print("media frame request selftest passed")
    }
}
