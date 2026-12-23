import Foundation

/// A stable, machine-readable result of importing an exchange file back into zsir-editroom.
/// The verifier intentionally checks identifiers and frame boundaries only. Native effects and
/// appearance still require a visual check in the target NLE.
struct ZsirNLEReadbackTimingMismatch: Codable, Equatable, Hashable {
    let clipID: String
    let expectedStartFrame: Int64
    let observedStartFrame: Int64
    let expectedEndFrame: Int64
    let observedEndFrame: Int64
    let toleranceFrames: Int64
}

struct ZsirNLEReadbackReport: Codable, Equatable {
    static let schema = "zsir.nle-readback.v1"
    let schema: String
    let profile: ZsirNLEProfile
    let path: String
    let status: String
    let expectedClipCount: Int
    let observedClipCount: Int
    let expectedClipIDs: [String]
    let observedClipIDs: [String]
    let missingClipIDs: [String]
    let extraClipIDs: [String]
    let timingMismatches: [ZsirNLEReadbackTimingMismatch]
    let warnings: [String]
    let sourceMismatchClipIDs: [String]
    let unverifiedClipIDs: [String]
}

private struct ZsirReadbackClip {
    var id: String
    var startFrame: Int64?
    var endFrame: Int64?
    var sourceStartFrame: Int64?
    var sourceEndFrame: Int64?
}

enum ZsirNLEReadbackError: LocalizedError {
    case unreadableFile
    case unsupportedProfile
    case malformed(String)

    var errorDescription: String? {
        switch self {
        case .unreadableFile: return "无法读取 NLE 交接文件。"
        case .unsupportedProfile: return "这个 NLE profile 没有可用的回读解析器。"
        case .malformed(let message): return "NLE 交接文件格式不完整：\(message)"
        }
    }
}

enum ZsirNLEReadbackVerifier {
    static func verify(profile: ZsirNLEProfile, fileURL: URL,
                       expected: [ZsirHandoffClipSnapshot], frameRate: ZsirFrameRate) throws -> ZsirNLEReadbackReport {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { throw ZsirNLEReadbackError.unreadableFile }
        let observed: [ZsirReadbackClip]
        switch profile {
        case .finalCutPro, .premierePro:
            observed = try ZsirXMLReadbackParser.parse(data: data, profile: profile, frameRate: frameRate)
        case .davinciResolve:
            observed = try parseOTIO(data: data, frameRate: frameRate)
        }
        return makeReport(profile: profile, path: fileURL.path, expected: expected, observed: observed)
    }

    /// Foundation-only entry point used by the regression self-test and by importers that already
    /// have the exchange bytes in memory.
    static func verify(profile: ZsirNLEProfile, data: Data, path: String = "<memory>",
                       expected: [ZsirHandoffClipSnapshot], frameRate: ZsirFrameRate) throws -> ZsirNLEReadbackReport {
        let observed: [ZsirReadbackClip]
        switch profile {
        case .finalCutPro, .premierePro:
            observed = try ZsirXMLReadbackParser.parse(data: data, profile: profile, frameRate: frameRate)
        case .davinciResolve:
            observed = try parseOTIO(data: data, frameRate: frameRate)
        }
        return makeReport(profile: profile, path: path, expected: expected, observed: observed)
    }

    private static func makeReport(profile: ZsirNLEProfile, path: String,
                                   expected: [ZsirHandoffClipSnapshot], observed: [ZsirReadbackClip]) -> ZsirNLEReadbackReport {
        let expectedIDs = expected.map { normalizeClipID($0.id) }.sorted()
        let observedIDs = observed.map { normalizeClipID($0.id) }.sorted()
        let expectedSet = Set(expectedIDs)
        let observedSet = Set(observedIDs)
        let missing = expectedSet.subtracting(observedSet).sorted()
        let extra = observedSet.subtracting(expectedSet).sorted()
        // Keep the first item for duplicate IDs so malformed round trips produce a report instead
        // of crashing while constructing a dictionary.
        var byID: [String: ZsirReadbackClip] = [:]
        for item in observed { byID[normalizeClipID(item.id)] = byID[normalizeClipID(item.id)] ?? item }
        // The handoff contract is frame-exact. A one-frame rounding difference is a review
        // failure, even when an NLE would normally consider it visually negligible.
        let tolerance: Int64 = 0
        var mismatches: [ZsirNLEReadbackTimingMismatch] = []
        var sourceMismatch: [String] = []
        var unverified: [String] = []
        for item in expected {
            guard let actual = byID[normalizeClipID(item.id)] else { continue }
            if (item.sourceStartFrame != nil && actual.sourceStartFrame != item.sourceStartFrame)
                || (item.sourceEndFrame != nil && actual.sourceEndFrame != item.sourceEndFrame) {
                sourceMismatch.append(item.id)
            }
            guard let start = actual.startFrame, let end = actual.endFrame, end > start else {
                unverified.append(item.id)
                continue
            }
            if abs(start - item.startFrame) > tolerance || abs(end - item.endFrame) > tolerance {
                mismatches.append(ZsirNLEReadbackTimingMismatch(clipID: item.id,
                    expectedStartFrame: item.startFrame, observedStartFrame: start,
                    expectedEndFrame: item.endFrame, observedEndFrame: end,
                    toleranceFrames: tolerance))
            }
        }
        mismatches.sort { $0.clipID < $1.clipID }
        var warnings: [String] = []
        if observedIDs.count != observedSet.count { warnings.append("交接文件包含重复的稳定 clip ID。") }
        if !extra.isEmpty { warnings.append("目标 NLE 产生了 zsir 未知的片段，需人工确认。") }
        if !mismatches.isEmpty { warnings.append("有片段的时间边界出现帧级偏差。") }
        if !sourceMismatch.isEmpty { warnings.append("源素材入点或出点改变，或缺少可核验的源时间。") }
        if !unverified.isEmpty { warnings.append("片段时间缺失，无法验证。") }
        let status = !missing.isEmpty ? "blocked" : warnings.isEmpty ? "ready" : "needs_review"
        return ZsirNLEReadbackReport(schema: ZsirNLEReadbackReport.schema, profile: profile, path: path,
            status: status, expectedClipCount: expected.count, observedClipCount: observed.count,
            expectedClipIDs: expectedIDs, observedClipIDs: observedIDs, missingClipIDs: missing,
            extraClipIDs: extra, timingMismatches: mismatches, warnings: warnings, sourceMismatchClipIDs: sourceMismatch.sorted(), unverifiedClipIDs: unverified.sorted())
    }

    private static func normalizeClipID(_ value: String) -> String {
        let lower = value.lowercased()
        return lower.hasPrefix("clip_") ? String(lower.dropFirst(5)) : lower
    }

    private static func parseOTIO(data: Data, frameRate: ZsirFrameRate) throws -> [ZsirReadbackClip] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ZsirNLEReadbackError.malformed("OTIO 根对象不是 JSON object")
        }
        var result: [ZsirReadbackClip] = []
        _ = walkOTIO(root, cursor: 0, frameRate: frameRate, result: &result)
        return result
    }

    private static func walkOTIO(_ object: [String: Any], cursor: Int64, frameRate: ZsirFrameRate,
                                 result: inout [ZsirReadbackClip]) -> Int64 {
        let schema = object["OTIO_SCHEMA"] as? String ?? ""
        if schema.hasPrefix("Clip.") {
            let metadata = ((object["metadata"] as? [String: Any])?["zsir"] as? [String: Any]) ?? [:]
            if let id = metadata["clip_id"] as? String, !id.isEmpty {
                let range = object["source_range"] as? [String: Any]
                let sourceDuration = otioFrames(range?["duration"] as? [String: Any], to: frameRate) ?? 0
                let scalar = ((object["effects"] as? [[String: Any]]) ?? [])
                    .compactMap { numberDouble($0["time_scalar"]) }
                    .first(where: { $0 > 0 }) ?? 1
                let computedDuration = scalar == 1 ? sourceDuration
                    : roundedDivision(sourceDuration * 1_000_000, Int64((scalar * 1_000_000).rounded()))
                let duration = computedDuration
                // The structural track cursor is the observed timeline position. Export metadata
                // describes the expected position but must not mask a move made in Resolve.
                let start = cursor
                let sourceIn = otioFrames(range?["start_time"] as? [String: Any], to: frameRate)
                result.append(ZsirReadbackClip(id: id, startFrame: start, endFrame: start + max(0, duration),
                                               sourceStartFrame: sourceIn, sourceEndFrame: sourceIn.map { $0 + sourceDuration }))
                return max(cursor, start + max(0, duration))
            }
            // Preserve the timeline cursor for a clip inserted by the target NLE without zsir
            // metadata. Its source range still occupies time even though it cannot be matched.
            return cursor + max(0, otioFrames((object["source_range"] as? [String: Any])?["duration"] as? [String: Any], to: frameRate) ?? 0)
        }
        if schema.hasPrefix("Gap.") {
            return cursor + max(0, otioFrames((object["source_range"] as? [String: Any])?["duration"] as? [String: Any], to: frameRate) ?? 0)
        }
        if let tracks = object["tracks"] as? [String: Any] {
            // A Timeline's Stack contains parallel tracks. Each track starts at timeline frame 0,
            // so the cursor must not advance from one track into the next.
            _ = walkOTIO(tracks, cursor: cursor, frameRate: frameRate, result: &result)
            return cursor
        }
        if schema.hasPrefix("Track.") {
            var trackCursor: Int64 = 0
            if let children = object["children"] as? [[String: Any]] {
                for child in children {
                    trackCursor = walkOTIO(child, cursor: trackCursor, frameRate: frameRate, result: &result)
                }
            }
            return cursor
        }
        guard let children = object["children"] as? [[String: Any]] else { return cursor }
        var next = cursor
        for child in children {
            next = walkOTIO(child, cursor: next, frameRate: frameRate, result: &result)
        }
        return next
    }

    private static func otioFrames(_ object: [String: Any]?, to rate: ZsirFrameRate) -> Int64? {
        guard let object, let value = numberInt64(object["value"]), let sourceRate = numberDouble(object["rate"]), sourceRate > 0 else { return nil }
        let sourceNum = Int64((sourceRate * 1_000_000).rounded())
        guard sourceNum > 0 else { return nil }
        // value / sourceRate seconds, converted to destination frames. The million denominator
        // keeps this deterministic for the decimal rate values written by our exporter.
        return roundedDivision(value * Int64(rate.numerator) * 1_000_000,
                               sourceNum * Int64(rate.denominator))
    }

    private static func numberInt64(_ value: Any?) -> Int64? {
        if let n = value as? NSNumber { return n.int64Value }
        if let s = value as? String { return Int64(s) }
        return nil
    }

    private static func numberDouble(_ value: Any?) -> Double? {
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }

    fileprivate static func roundedDivision(_ numerator: Int64, _ denominator: Int64) -> Int64 {
        guard denominator != 0 else { return 0 }
        let sign: Int64 = (numerator < 0) == (denominator < 0) ? 1 : -1
        let n = numerator.magnitude, d = denominator.magnitude
        return sign * Int64((n + d / 2) / d)
    }
}

private final class ZsirXMLReadbackParser: NSObject, XMLParserDelegate {
    private struct Element { var name: String; var text = "" }
    private struct PendingClip {
        var tag: String
        var id: String?
        var note: String = ""
        var values: [String: String] = [:]
    }
    private var elements: [Element] = []
    private var clips: [PendingClip] = []
    private var output: [ZsirReadbackClip] = []
    private let profile: ZsirNLEProfile
    private let frameRate: ZsirFrameRate

    private init(profile: ZsirNLEProfile, frameRate: ZsirFrameRate) {
        self.profile = profile
        self.frameRate = frameRate
    }

    static func parse(data: Data, profile: ZsirNLEProfile, frameRate: ZsirFrameRate) throws -> [ZsirReadbackClip] {
        let parser = ZsirXMLReadbackParser(profile: profile, frameRate: frameRate)
        let xml = XMLParser(data: data)
        xml.delegate = parser
        guard xml.parse() else { throw ZsirNLEReadbackError.malformed(xml.parserError?.localizedDescription ?? "XML 解析失败") }
        return parser.output
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        elements.append(Element(name: name))
        let tag = name.lowercased()
        if isClipTag(tag) {
            var values: [String: String] = [:]
            for key in ["offset", "start", "end", "duration", "in", "out"] {
                if let value = attributeDict[key] { values[key] = value }
            }
            // Connected FCPXML clips express offset in the parent's source-time space. Convert
            // it to the sequence space while the parent is still on the parser stack.
            if attributeDict["lane"] != nil, let parent = clips.last,
               let childOffset = frameValue(attributeDict["offset"]),
               let parentOffset = frameValue(parent.values["__resolved_start"] ?? parent.values["offset"]),
               let parentSource = frameValue(parent.values["start"]) {
                values["__resolved_start"] = String(parentOffset + childOffset - parentSource)
            }
            clips.append(PendingClip(tag: tag, id: attributeDict["id"], values: values))
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        elements[elements.count - 1].text += string
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard !elements.isEmpty else { return }
        let element = elements.removeLast()
        let tag = name.lowercased()
        if let index = clips.indices.last {
            let text = element.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if tag == "note" || tag == "lognote" { clips[index].note += text }
            if ["start", "end", "in", "out", "offset", "duration"].contains(tag), !text.isEmpty { clips[index].values[tag] = text }
            if isClipTag(tag) {
                let clip = clips.removeLast()
                let id = extractID(clip) ?? clip.id?.replacingOccurrences(of: "clip_", with: "")
                if let id, !id.isEmpty {
                    // FCPXML `offset` is the timeline position. `start` is the source in-point.
                    let start = frameValue(clip.values["__resolved_start"])
                        ?? frameValue(clip.values[profile == .finalCutPro ? "offset" : "start"])
                    let end = frameValue(clip.values["end"]) ?? start.map { $0 + (frameValue(clip.values["duration"]) ?? 0) }
                    let sourceStart = frameValue(clip.values[profile == .finalCutPro ? "start" : "in"])
                    var sourceEnd = frameValue(clip.values["out"])
                    if profile == .finalCutPro, let sourceStart, let duration = frameValue(clip.values["duration"]) {
                        sourceEnd = sourceStart + duration
                    }
                    output.append(ZsirReadbackClip(id: normalizeID(id), startFrame: start, endFrame: end,
                                                   sourceStartFrame: sourceStart, sourceEndFrame: sourceEnd))
                }
            }
        }
    }

    private func isClipTag(_ tag: String) -> Bool {
        ["asset-clip", "clipitem", "clip", "title", "video", "audio"].contains(tag)
    }

    private func extractID(_ clip: PendingClip) -> String? {
        let pattern = #"zsir\.clip_id\s*=\s*([0-9a-fA-F-]+)"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: clip.note, range: NSRange(location: 0, length: clip.note.utf16.count)),
           let range = Range(match.range(at: 1), in: clip.note) { return String(clip.note[range]) }
        if let match = clip.note.range(of: "zsir clip ") {
            let value = clip.note[match.upperBound...].split(whereSeparator: { $0 == " " || $0 == "\n" }).first
            if let value { return String(value) }
        }
        return nil
    }

    private func frameValue(_ value: String?) -> Int64? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let integer = Int64(trimmed) { return integer }
        let clean = trimmed.hasSuffix("s") ? String(trimmed.dropLast()) : trimmed
        let pieces = clean.split(separator: "/", omittingEmptySubsequences: false)
        let numerator: Int64
        let denominator: Int64
        if pieces.count == 2, let n = Int64(pieces[0]), let d = Int64(pieces[1]), d != 0 {
            numerator = n; denominator = d
        } else if let decimal = decimalFraction(clean) {
            numerator = decimal.0; denominator = decimal.1
        } else { return nil }
        return ZsirNLEReadbackVerifier.roundedDivision(numerator * Int64(frameRate.numerator), denominator * Int64(frameRate.denominator))
    }

    private func decimalFraction(_ value: String) -> (Int64, Int64)? {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, let whole = Int64(parts[0]) else { return nil }
        guard parts.count == 2 else { return (whole, 1) }
        let digits = String(parts[1])
        guard let fraction = Int64(digits) else { return nil }
        let scale = Int64(pow10(digits.count))
        return (whole >= 0 ? whole * scale + fraction : whole * scale - fraction, scale)
    }

    private func pow10(_ power: Int) -> Int { (0..<power).reduce(1) { value, _ in value * 10 } }

    private func normalizeID(_ value: String) -> String {
        let lower = value.lowercased()
        return lower.hasPrefix("clip_") ? String(lower.dropFirst(5)) : lower
    }
}
