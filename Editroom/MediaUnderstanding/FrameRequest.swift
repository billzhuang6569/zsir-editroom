import Foundation

/// Sanitises the frame requests accepted by the read-only media understanding tools.
/// Keeping this Foundation-only makes the bounds and sampling policy testable without Xcode.
enum FrameRequest {
    static let maximumCount = 12
    static let defaultCount = 6

    /// Returns deterministic source times in ascending order. Explicit times are clamped to the
    /// playable part of a file and generated times are centred in evenly sized intervals.
    static func times(duration: Double, frames: Int? = nil, explicit: [Double]? = nil) -> [Double] {
        guard duration.isFinite, duration > 0 else { return [] }
        let last = max(0, duration - 0.05)
        if let explicit, !explicit.isEmpty {
            return explicit
                .filter(\.isFinite)
                .prefix(maximumCount)
                .map { min(last, max(0, $0)) }
                .sorted()
        }
        let count = min(maximumCount, max(1, frames ?? defaultCount))
        return (0..<count).map { (Double($0) + 0.5) * duration / Double(count) }
    }
}
