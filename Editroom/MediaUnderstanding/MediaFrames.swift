import AppKit
import ImageIO

/// Read-only frame extraction for agents. It always reads the existing source URL and never writes
/// beside or replaces the original media.
enum MediaFrames {
    struct Frame {
        let sourceTime: Double?
        let jpeg: Data
    }

    static func make(_ asset: MediaAsset, frames: Int = FrameRequest.defaultCount,
                     at explicitTimes: [Double]? = nil) async -> [Frame]? {
        if asset.kind == .image {
            guard let source = CGImageSourceCreateWithURL(asset.url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceThumbnailMaxPixelSize: 1280,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                  ] as CFDictionary),
                  let jpeg = encode(image) else { return nil }
            return [Frame(sourceTime: nil, jpeg: jpeg)]
        }
        guard asset.kind == .video else { return nil }
        let wanted = FrameRequest.times(duration: asset.duration, frames: frames, explicit: explicitTimes)
        guard !wanted.isEmpty else { return nil }
        let sampled = await VideoFrameSampler.frames(in: asset.url, at: wanted, maxSize: CGSize(width: 768, height: 768))
        let output = sampled.compactMap { sample -> Frame? in
            guard let jpeg = encode(sample.image) else { return nil }
            return Frame(sourceTime: sample.time, jpeg: jpeg)
        }
        return output.isEmpty ? nil : output
    }

    private static func encode(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.86])
    }
}
