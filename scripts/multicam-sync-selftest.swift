import Foundation

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fputs("MULTICAM SYNC SELFTEST FAILED: \(message)\n", stderr); exit(1) }
}

@main
private struct MulticamSyncSelfTest {
    static func main() {
        let referenceID = UUID(), otherID = UUID()
        var reference = [Float](repeating: 0, count: 2_000)
        reference[400] = 1; reference[401] = 0.7; reference[1_200] = 0.8
        var delayed = [Float](repeating: 0, count: 2_200)
        delayed[500] = 0.9; delayed[501] = 0.6; delayed[1_300] = 0.7
        let plan = MulticamSyncPlanner.estimate(referenceID: referenceID, reference: reference,
                                                  others: [(referenceID, reference), (otherID, delayed)],
                                                  sampleRate: 100, maximumOffset: 5)
        let ref = plan.entries.first { $0.assetID == referenceID }!
        let match = plan.entries.first { $0.assetID == otherID }!
        check(ref.status == "reference" && ref.offsetSeconds == 0, "reference entry")
        check(abs(match.offsetSeconds + 1) < 0.05, "camera that started earlier shifts earlier")
        check(match.score > 0.8 && match.status == "matched", "correlation score")
        print("MULTICAM SYNC SELFTEST PASSED")
    }
}
