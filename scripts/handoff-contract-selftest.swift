import Foundation

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fputs("HANDOFF CONTRACT SELFTEST FAILED: \(message)\n", stderr); exit(1) }
}

@main
private struct HandoffContractSelfTest {
    static func main() {
        let clips = [
            ZsirHandoffClipSnapshot(id: "b", startFrame: 25, endFrame: 50, lossFlags: ["linked_clip"]),
            ZsirHandoffClipSnapshot(id: "a", startFrame: 0, endFrame: 25, lossFlags: ["speed_ramp", "transition_in"])
        ]
        let report = ZsirHandoffPlanner.report(projectID: "prj-test", profile: .davinciResolve, clips: clips)
        check(report.status == "blocked", "speed ramp blocks handoff")
        check(report.errorCount == 1 && report.warningCount == 1, "severity counts")
        check(report.issues.first?.clipID == "a" && report.issues.first?.code == "speed_ramp", "deterministic issue order")
        let review = ZsirHandoffPlanner.report(projectID: "prj-test", profile: .finalCutPro,
                                               clips: [ZsirHandoffClipSnapshot(id: "c", startFrame: 0, endFrame: 25,
                                                                               lossFlags: ["transition_in"])])
        check(review.status == "needs_acceptance", "warnings require explicit acceptance")
        print("HANDOFF CONTRACT SELFTEST PASSED")
    }
}
