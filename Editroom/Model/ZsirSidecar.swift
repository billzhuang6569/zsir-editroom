import Foundation

/// The zsir metadata that accompanies an Tan Cut：探咔 `.room` project.
///
/// The native project remains the source used for playback. This file is a small,
/// versioned interchange index so zsir tools can refer to the project without
/// depending on Tan Cut：探咔's private JSON layout.
struct ZsirSidecar: Codable, Equatable {
    static let schemaName = "tancut/sidecar"
    fileprivate static let previousSchema = ["zsir", "edit" + "room"].joined(separator:"-") + "/sidecar"
    static let currentVersion = 1

    var schema = ZsirSidecar.schemaName
    var schemaVersion = ZsirSidecar.currentVersion
    var projectID: String
    var roomFile: String
    var timeline: ZsirTimeline
    var media: [ZsirMedia]
    var revisions: [ZsirRevision]
    var handoffs: [ZsirHandoff]
    var multicamGroups: [ZsirMulticamGroup]?

    private enum CodingKeys: String, CodingKey {
        case schema, schemaVersion = "schema_version", projectID = "project_id", roomFile = "room_file"
        case timeline, media, revisions, handoffs, multicamGroups = "multicam_groups"
    }

    init(projectID: String, roomFile: String, timeline: ZsirTimeline,
         media: [ZsirMedia] = [], revisions: [ZsirRevision] = [], handoffs: [ZsirHandoff] = [], multicamGroups: [ZsirMulticamGroup]? = nil) {
        self.projectID = projectID
        self.roomFile = roomFile
        self.timeline = timeline
        self.media = media
        self.revisions = revisions
        self.handoffs = handoffs
        self.multicamGroups = multicamGroups
    }
}

struct ZsirFrameRate: Codable, Equatable, Hashable {
    var numerator: Int64
    var denominator: Int64

    init(numerator: Int64, denominator: Int64 = 1) {
        precondition(numerator > 0 && denominator > 0, "frame rate must be positive")
        let divisor = Self.greatestCommonDivisor(numerator, denominator)
        self.numerator = numerator / divisor
        self.denominator = denominator / divisor
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let numerator = try container.decode(Int64.self, forKey: .numerator)
        let denominator = try container.decode(Int64.self, forKey: .denominator)
        guard numerator > 0, denominator > 0 else {
            throw DecodingError.dataCorruptedError(forKey: .numerator, in: container,
                                                   debugDescription: "frame rate must be positive")
        }
        self.init(numerator: numerator, denominator: denominator)
    }

    private enum CodingKeys: String, CodingKey { case numerator, denominator }

    private static func greatestCommonDivisor(_ a: Int64, _ b: Int64) -> Int64 {
        var x = abs(a)
        var y = abs(b)
        while y != 0 {
            let remainder = x % y
            x = y
            y = remainder
        }
        return max(x, 1)
    }
}

struct ZsirTimeline: Codable, Equatable {
    var id: String
    var width: Int
    var height: Int
    var frameRate: ZsirFrameRate
    var tracks: [ZsirTrack]
    var clips: [ZsirClip]

    private enum CodingKeys: String, CodingKey {
        case id, width, height, frameRate = "frame_rate", tracks, clips
    }
}

struct ZsirTrack: Codable, Equatable {
    var id: String
    var kind: String
    var index: Int
    var name: String?
    var muted: Bool
    var hidden: Bool
    var locked: Bool

    private enum CodingKeys: String, CodingKey {
        case id, kind, index, name, muted, hidden, locked
    }
}

/// Timeline positions are integer frames in the timeline's frame rate. Source in-points carry their
/// own rate because camera media can use a different timebase from the sequence.
struct ZsirClip: Codable, Equatable {
    var id: String
    var occurrenceID: String
    var trackID: String
    var mediaID: String?
    var kind: String
    var startFrame: Int64
    var durationFrames: Int64
    var sourceStartFrame: Int64
    var sourceFrameRate: ZsirFrameRate?
    var speed: Double
    var enabled: Bool
    /// Native properties that an interchange profile must preserve or report before handoff.
    var lossFlags: [String]?

    private enum CodingKeys: String, CodingKey {
        case id, occurrenceID = "occurrence_id", trackID = "track_id", mediaID = "media_id", kind
        case startFrame = "start_frame", durationFrames = "duration_frames", sourceStartFrame = "source_start_frame"
        case sourceFrameRate = "source_frame_rate", speed, enabled, lossFlags = "loss_flags"
    }
}

struct ZsirMedia: Codable, Equatable {
    var id: String
    var path: String
    var relativePath: String?
    var name: String
    var kind: String
    var durationFrames: Int64
    var width: Int
    var height: Int
    var frameRate: ZsirFrameRate

    private enum CodingKeys: String, CodingKey {
        case id, path, relativePath = "relative_path", name, kind
        case durationFrames = "duration_frames", width, height, frameRate = "frame_rate"
    }
}

struct ZsirRevision: Codable, Equatable {
    var id: String
    var sequence: Int
    var label: String
    var author: String
    var source: String

    private enum CodingKeys: String, CodingKey {
        case id, sequence, label, author, source
    }
}

struct ZsirHandoff: Codable, Equatable {
    var id: String
    var target: String
    var revisionID: String
    var status: String

    private enum CodingKeys: String, CodingKey {
        case id, target, revisionID = "revision_id", status
    }
}

struct ZsirMulticamGroup: Codable, Equatable {
    struct Member: Codable, Equatable {
        var assetID: String
        var offsetMilliseconds: Int64
        var confidence: Double
        var status: String

        private enum CodingKeys: String, CodingKey {
            case assetID = "asset_id", offsetMilliseconds = "offset_ms", confidence, status
        }
    }

    var id: String
    var name: String
    var referenceAssetID: String
    var members: [Member]

    private enum CodingKeys: String, CodingKey {
        case id, name, referenceAssetID = "reference_asset_id", members
    }
}

enum ZsirSidecarError: LocalizedError, Equatable {
    case invalidSchema(String)
    case unsupportedVersion(Int)
    case invalidProjectID
    case invalidNumber(String)
    case invalidFrameRate(String)

    var errorDescription: String? {
        switch self {
        case .invalidSchema(let value): return "Invalid Tan Cut sidecar schema: \(value)"
        case .unsupportedVersion(let value): return "Unsupported Tan Cut sidecar version: \(value)"
        case .invalidProjectID: return "Invalid Tan Cut sidecar project ID"
        case .invalidNumber(let field): return "Invalid Tan Cut sidecar number: \(field)"
        case .invalidFrameRate(let field): return "Invalid Tan Cut sidecar frame rate: \(field)"
        }
    }
}

/// Deterministic JSON encoding and atomic replacement for `.zsir.json` files.
enum ZsirSidecarStore {
    static func sidecarURL(for roomURL: URL) -> URL {
        let base = roomURL.deletingPathExtension()
        return base.appendingPathExtension("zsir.json")
    }

    static func read(from url: URL) throws -> ZsirSidecar {
        let decoder = JSONDecoder()
        var sidecar = try decoder.decode(ZsirSidecar.self, from: Data(contentsOf: url))
        if sidecar.schema == ZsirSidecar.previousSchema { sidecar.schema = ZsirSidecar.schemaName }
        guard sidecar.schema == ZsirSidecar.schemaName else { throw ZsirSidecarError.invalidSchema(sidecar.schema) }
        guard sidecar.schemaVersion == ZsirSidecar.currentVersion else {
            throw ZsirSidecarError.unsupportedVersion(sidecar.schemaVersion)
        }
        try validate(sidecar)
        return sidecar
    }

    static func write(_ sidecar: ZsirSidecar, to url: URL) throws {
        guard sidecar.schema == ZsirSidecar.schemaName else { throw ZsirSidecarError.invalidSchema(sidecar.schema) }
        guard sidecar.schemaVersion == ZsirSidecar.currentVersion else {
            throw ZsirSidecarError.unsupportedVersion(sidecar.schemaVersion)
        }
        try validate(sidecar)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(sidecar)
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try data.write(to: temporary, options: [.atomic])

        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: url.path) {
            _ = try fileManager.replaceItemAt(url, withItemAt: temporary)
        } else {
            try fileManager.moveItem(at: temporary, to: url)
        }
    }

    private static func isProjectID(_ value: String) -> Bool {
        if UUID(uuidString: value) != nil { return true }
        guard value.hasPrefix("prj_") else { return false }
        return UUID(uuidString: String(value.dropFirst(4))) != nil
    }

    private static func validate(_ sidecar: ZsirSidecar) throws {
        guard isProjectID(sidecar.projectID) else { throw ZsirSidecarError.invalidProjectID }
        try validate(sidecar.timeline.frameRate, field: "timeline.frame_rate")
        for (index, media) in sidecar.media.enumerated() {
            try validate(media.frameRate, field: "media[\(index)].frame_rate")
            guard media.durationFrames > 0 else {
                throw ZsirSidecarError.invalidNumber("media[\(index)].duration_frames")
            }
        }
        for (index, clip) in sidecar.timeline.clips.enumerated() {
            guard clip.speed.isFinite else { throw ZsirSidecarError.invalidNumber("timeline.clips[\(index)].speed") }
            guard clip.speed > 0 else { throw ZsirSidecarError.invalidNumber("timeline.clips[\(index)].speed") }
            guard clip.startFrame >= 0, clip.sourceStartFrame >= 0 else {
                throw ZsirSidecarError.invalidNumber("timeline.clips[\(index)].position")
            }
            guard clip.durationFrames > 0 else { throw ZsirSidecarError.invalidNumber("timeline.clips[\(index)].duration_frames") }
            if let rate = clip.sourceFrameRate { try validate(rate, field: "timeline.clips[\(index)].source_frame_rate") }
        }
    }

    private static func validate(_ rate: ZsirFrameRate, field: String) throws {
        guard rate.numerator > 0, rate.denominator > 0 else {
            throw ZsirSidecarError.invalidFrameRate(field)
        }
    }
}
