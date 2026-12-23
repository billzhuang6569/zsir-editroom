import AVFoundation
import Foundation
import ImageIO
import Vision

/// Finds visually similar faces without writing a face database or changing source media. The search
/// returns a report only. A later approved edit can use the returned asset and source times.
enum PersonSearch {
    struct Match: Equatable {
        let assetID: UUID
        let times: [Double]
        let distance: Float
        let confidence: Double
        let faceCount: Int
    }

    static func find(reference: MediaAsset, referenceTime: Double?, candidates: [MediaAsset], maximumAssets: Int = 200) async -> [Match]? {
        guard let referenceImage = await image(for: reference, at: referenceTime) else { return nil }
        let referencePrints = facePrints(referenceImage)
        guard !referencePrints.isEmpty else { return nil }
        var matches: [Match] = []
        for asset in candidates.prefix(maximumAssets) where asset.id != reference.id && asset.kind != .audio {
            let times = FrameRequest.times(duration: asset.duration, frames: 8)
            let images: [(Double?, CGImage)]
            if asset.kind == .image, let image = imageAsset(asset) {
                images = [(nil, image)]
            } else {
                images = await VideoFrameSampler.frames(in: asset.url, at: times, maxSize: CGSize(width: 640, height: 640))
                    .map { ($0.time, $0.image) }
            }
            var hits: [Double] = []
            var best = Float.greatestFiniteMagnitude
            var faceCount = 0
            for (time, image) in images {
                let prints = facePrints(image)
                faceCount += prints.count
                guard !prints.isEmpty else { continue }
                var frameBest = Float.greatestFiniteMagnitude
                for candidate in prints {
                    for known in referencePrints {
                        var distance: Float = .greatestFiniteMagnitude
                        try? candidate.computeDistance(&distance, to: known)
                        frameBest = min(frameBest, distance)
                    }
                }
                guard frameBest.isFinite else { continue }
                best = min(best, frameBest)
                if frameBest <= 0.62, let time { hits.append(time) }
            }
            guard best.isFinite, best <= 0.62, (!hits.isEmpty || asset.kind == .image) else { continue }
            let confidence = max(0, min(1, Double(1 - best / 0.9)))
            guard confidence >= 0.25 else { continue }
            matches.append(Match(assetID: asset.id, times: hits, distance: best, confidence: confidence, faceCount: faceCount))
        }
        return matches.sorted {
            if $0.distance != $1.distance { return $0.distance < $1.distance }
            return $0.assetID.uuidString < $1.assetID.uuidString
        }
    }

    private static func image(for asset: MediaAsset, at time: Double?) async -> CGImage? {
        if asset.kind == .image { return imageAsset(asset) }
        guard asset.kind == .video else { return nil }
        let t = min(max(0, time ?? asset.duration / 2), max(0, asset.duration - 0.05))
        return await VideoFrameSampler.frames(in: asset.url, at: [t], maxSize: CGSize(width: 768, height: 768)).first?.image
    }

    private static func imageAsset(_ asset: MediaAsset) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(asset.url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 768,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ] as CFDictionary)
    }

    private static func facePrints(_ image: CGImage) -> [VNFeaturePrintObservation] {
        let faceRequest = VNDetectFaceRectanglesRequest()
        guard (try? VNImageRequestHandler(cgImage: image).perform([faceRequest])) != nil else { return [] }
        guard let faces = faceRequest.results, !faces.isEmpty else { return [] }
        let width = CGFloat(image.width), height = CGFloat(image.height)
        return faces.compactMap { face in
            let b = face.boundingBox
            let rect = CGRect(x: b.minX * width, y: (1 - b.maxY) * height,
                              width: b.width * width, height: b.height * height).insetBy(dx: -width * 0.04, dy: -height * 0.04)
            guard let crop = image.cropping(to: rect.intersection(CGRect(x: 0, y: 0, width: width, height: height))) else { return nil }
            let request = VNGenerateImageFeaturePrintRequest()
            guard (try? VNImageRequestHandler(cgImage: crop).perform([request])) != nil else { return nil }
            return request.results?.first as? VNFeaturePrintObservation
        }
    }
}
