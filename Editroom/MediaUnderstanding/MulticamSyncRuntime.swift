import Foundation

/// App-facing audio loader for the Foundation-only sync planner. It uses the existing decoder and never writes
/// beside the source media.
enum MulticamSyncRuntime {
    static func fromAssets(reference: MediaAsset, others: [MediaAsset], maximumOffset: Double = 30) async -> MulticamSyncPlan? {
        let sampleRate = 2_000.0
        guard let ref = await MediaAnalyzer.readMono(reference.url, rate:sampleRate, audioStreamID:reference.audioStreamID) else { return nil }
        let limit = Int(sampleRate * 300)
        var loaded: [(UUID, [Float])] = [(reference.id, Array(ref.prefix(limit)))]
        var failures: [MulticamSyncEntry] = []
        for asset in others where asset.id != reference.id {
            guard asset.kind != .image, asset.hasAudio || asset.kind == .audio else {
                failures.append(MulticamSyncEntry(assetID: asset.id, offsetSeconds: 0, score: 0, status: "no_audio"))
                continue
            }
            if let samples = await MediaAnalyzer.readMono(asset.url, rate:sampleRate, audioStreamID:asset.audioStreamID) {
                loaded.append((asset.id, Array(samples.prefix(limit))))
            } else {
                failures.append(MulticamSyncEntry(assetID: asset.id, offsetSeconds: 0, score: 0, status: "unreadable_audio"))
            }
        }
        let plan = MulticamSyncPlanner.estimate(referenceID: reference.id, reference: loaded[0].1, others: loaded,
                                                sampleRate: sampleRate, maximumOffset: maximumOffset)
        return MulticamSyncPlan(referenceID: plan.referenceID, entries: plan.entries + failures,
                                envelopeRate: plan.envelopeRate)
    }
}
