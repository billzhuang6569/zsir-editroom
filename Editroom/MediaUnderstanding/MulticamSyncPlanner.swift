import Foundation

/// An audio-only sync estimate. `offsetSeconds` is the timeline start to apply to an asset relative to
/// the reference, with `reference_time = asset_time + offset_seconds`. A negative value means the asset
/// began earlier and should be shifted earlier on the shared timeline.
struct MulticamSyncEntry: Equatable {
    let assetID: UUID
    let offsetSeconds: Double
    let score: Double
    let status: String
}

struct MulticamSyncPlan: Equatable {
    let referenceID: UUID
    let entries: [MulticamSyncEntry]
    let envelopeRate: Double
}

enum MulticamSyncPlanner {
    /// Estimates offsets from mono samples. The signals are reduced to a low-rate energy envelope first,
    /// making this deterministic and resilient to different camera codecs and gain levels.
    static func estimate(referenceID: UUID, reference: [Float], others: [(UUID, [Float])],
                         sampleRate: Double, maximumOffset: Double = 30) -> MulticamSyncPlan {
        let envelopeRate = 100.0
        let ref = envelope(reference, sampleRate: sampleRate, envelopeRate: envelopeRate)
        let maxLag = max(1, Int(maximumOffset * envelopeRate))
        let entries = others.map { id, samples -> MulticamSyncEntry in
            if id == referenceID { return MulticamSyncEntry(assetID: id, offsetSeconds: 0, score: 1, status: "reference") }
            let candidate = envelope(samples, sampleRate: sampleRate, envelopeRate: envelopeRate)
            guard ref.count > 20, candidate.count > 20 else {
                return MulticamSyncEntry(assetID: id, offsetSeconds: 0, score: 0, status: "insufficient_audio")
            }
            let result = bestLag(reference: ref, candidate: candidate, maximumLag: maxLag)
            let score = max(0, min(1, result.score))
            let status = score >= 0.35 ? "matched" : "low_confidence"
            return MulticamSyncEntry(assetID: id, offsetSeconds: -Double(result.lag) / envelopeRate,
                                     score: score, status: status)
        }
        return MulticamSyncPlan(referenceID: referenceID, entries: entries, envelopeRate: envelopeRate)
    }

    private static func envelope(_ samples: [Float], sampleRate: Double, envelopeRate: Double) -> [Float] {
        guard sampleRate.isFinite, sampleRate > 0, envelopeRate > 0, !samples.isEmpty else { return [] }
        let bucket = max(1, Int((sampleRate / envelopeRate).rounded()))
        var result: [Float] = []
        result.reserveCapacity(samples.count / bucket)
        var i = 0
        while i < samples.count {
            let end = min(samples.count, i + bucket)
            var sum: Float = 0
            for value in samples[i..<end] { sum += abs(value) }
            result.append(sum / Float(max(1, end - i)))
            i = end
        }
        // Remove DC/gain differences so correlation follows speech transients and claps, not camera volume.
        let mean = result.reduce(0, +) / Float(max(1, result.count))
        let variance = result.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(max(1, result.count))
        let scale = max(variance.squareRoot(), 1e-6)
        return result.map { ($0 - mean) / scale }
    }

    private static func bestLag(reference: [Float], candidate: [Float], maximumLag: Int) -> (lag: Int, score: Double) {
        var best = (lag: 0, score: -Double.infinity)
        for lag in -maximumLag...maximumLag {
            let startRef = max(0, -lag)
            let startCandidate = max(0, lag)
            let count = min(reference.count - startRef, candidate.count - startCandidate)
            let minimumOverlap = max(300, min(reference.count, candidate.count) / 2)
            guard count >= minimumOverlap else { continue }
            var dot: Double = 0, refEnergy: Double = 0, candidateEnergy: Double = 0
            for i in 0..<count {
                let a = Double(reference[startRef + i]), b = Double(candidate[startCandidate + i])
                dot += a * b
                refEnergy += a * a
                candidateEnergy += b * b
            }
            guard refEnergy > 0, candidateEnergy > 0 else { continue }
            let score = dot / (refEnergy.squareRoot() * candidateEnergy.squareRoot())
            if score > best.score { best = (lag, score) }
        }
        return best.score.isFinite ? best : (0, 0)
    }

}
