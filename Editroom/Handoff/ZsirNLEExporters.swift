import Foundation

/// Deterministic, dependency-free interchange writers. They carry stable zsir identifiers in metadata
/// so a later readback can match clips without relying on display names. Unsupported native effects
/// remain in the handoff report instead of being silently flattened.
enum ZsirNLEExporters {
    enum Failure: LocalizedError {
        case unsupportedProfile
        case missingMedia(String)
        case existingFile(URL)

        var errorDescription: String? {
            switch self {
            case .unsupportedProfile: return "这个交接 profile 没有可用的导出器。"
            case .missingMedia(let name): return "交接素材不存在：\(name)"
            case .existingFile(let url): return "目标文件已经存在，为避免覆盖而停止：\(url.path)"
            }
        }
    }

    static func write(project: Project, title: String, profile: ZsirNLEProfile, to url: URL,
                      projectID: String = "unsaved-project") throws {
        var isDirectory: ObjCBool = false
        guard !FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw Failure.existingFile(url)
        }
        let payload: String
        switch profile {
        case .finalCutPro:
            payload = FCPXMLExporter.generate(project: project, title: title)
        case .davinciResolve:
            payload = try otio(project: project, title: title, projectID: projectID)
        case .premierePro:
            payload = try xmeml(project: project, title: title, projectID: projectID)
        }
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).zsir-\(UUID().uuidString).tmp")
        do {
            try payload.write(to: temporary, atomically: true, encoding: .utf8)
            do {
                // FileManager.moveItem fails when another process created the destination after our
                // initial check, so the final move does not replace a user's file.
                try FileManager.default.moveItem(at: temporary, to: url)
            } catch {
                if FileManager.default.fileExists(atPath: url.path) { throw Failure.existingFile(url) }
                throw error
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    static func otio(project: Project, title: String, projectID: String = "unsaved-project") throws -> String {
        let sidecar = ZsirProjectAdapter.makeSidecar(from: project,
                                                     roomURL: URL(fileURLWithPath: "\(title.isEmpty ? "Untitled" : title).room"))
        let mediaByID = Dictionary(uniqueKeysWithValues: sidecar.media.map { ($0.id, $0) })
        let clipByID = Dictionary(uniqueKeysWithValues: zip(project.clips, sidecar.timeline.clips).map { ($0.0.id, ($0.0, $0.1)) })
        let tracks = try sidecar.timeline.tracks.sorted { $0.kind == $1.kind ? $0.index < $1.index : $0.kind == "video" }
            .map { track throws -> [String: Any] in
                let clips = project.clips.filter { $0.trackID.uuidString.lowercased() == track.id.replacingOccurrences(of: "trk_", with: "") }
                    .sorted { $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start < $1.start }
                var children: [[String: Any]] = []
                var cursor = 0
                for clip in clips {
                    guard let pair = clipByID[clip.id] else { continue }
                    let native = pair.0, zclip = pair.1
                    if zclip.startFrame > cursor {
                        children.append(["OTIO_SCHEMA": "Gap.1", "source_range": range(start: 0, duration: zclip.startFrame - cursor, rate: sidecar.timeline.frameRate)])
                    }
                    guard let mediaID = zclip.mediaID, let media = mediaByID[mediaID] else {
                        if native.assetID != nil { throw Failure.missingMedia(native.id.uuidString) }
                        continue
                    }
                    let sourceRate = zclip.sourceFrameRate ?? media.frameRate
                    let sourceDuration = max(1, Int64((Double(zclip.durationFrames)
                                                       * Double(sidecar.timeline.frameRate.denominator)
                                                       / Double(sidecar.timeline.frameRate.numerator)
                                                       * Double(max(0.001, abs(native.speed)))
                                                       * Double(sourceRate.numerator)
                                                       / Double(sourceRate.denominator)).rounded()))
                    var effects: [[String: Any]] = []
                    if native.isFreeze {
                        effects.append(["OTIO_SCHEMA": "FreezeFrame.1", "name": "", "effect_name": "FreezeFrame", "enabled": true, "time_scalar": 0])
                    } else if abs(native.speed - 1) > 0.0001 {
                        effects.append(["OTIO_SCHEMA": "LinearTimeWarp.1", "name": "", "effect_name": "LinearTimeWarp", "enabled": true, "time_scalar": native.speed])
                    }
                    var metadata: [String: Any] = ["clip_id": zclip.id, "occurrence_id": zclip.occurrenceID,
                                                    "media_id": media.id, "track_id": zclip.trackID]
                    if let linkID = native.linkID { metadata["link_id"] = linkID.uuidString.lowercased() }
                    children.append([
                        "OTIO_SCHEMA": "Clip.2", "name": media.name,
                        "metadata": ["zsir": metadata],
                        "source_range": ["OTIO_SCHEMA": "TimeRange.1",
                                          "start_time": rationalTime(value: zclip.sourceStartFrame, rate: sourceRate),
                                          "duration": rationalTime(value: sourceDuration, rate: sourceRate)],
                        "effects": effects,
                        "enabled": true,
                        "media_references": ["DEFAULT_MEDIA": [
                            "OTIO_SCHEMA": "ExternalReference.1", "name": media.name,
                            "target_url": URL(fileURLWithPath: media.path).absoluteString,
                            "available_range": ["OTIO_SCHEMA": "TimeRange.1",
                                                 "start_time": rationalTime(value: 0, rate: media.frameRate),
                                                 "duration": rationalTime(value: media.durationFrames, rate: media.frameRate)]
                        ]], "active_media_reference_key": "DEFAULT_MEDIA"
                    ])
                    cursor = max(cursor, zclip.startFrame + zclip.durationFrames)
                }
                return ["OTIO_SCHEMA": "Track.1", "name": track.name ?? "\(track.kind == "video" ? "V" : "A")\(track.index + 1)",
                        "kind": track.kind == "video" ? "Video" : "Audio", "children": children,
                        "metadata": ["zsir": ["track_id": track.id, "index": track.index]]]
            }
        let root: [String: Any] = ["OTIO_SCHEMA": "Timeline.1", "name": title.isEmpty ? "Untitled" : title,
                                    "metadata": ["zsir": ["project_id": projectID, "schema": "zsir-editroom/otio.v1"]],
                                    "tracks": ["OTIO_SCHEMA": "Stack.1", "children": tracks]]
        return try jsonString(root)
    }

    static func xmeml(project: Project, title: String, projectID: String = "unsaved-project") throws -> String {
        let sidecar = ZsirProjectAdapter.makeSidecar(from: project,
                                                     roomURL: URL(fileURLWithPath: "\(title.isEmpty ? "Untitled" : title).room"))
        let mediaByID = Dictionary(uniqueKeysWithValues: sidecar.media.map { ($0.id, $0) })
        let rate = sidecar.timeline.frameRate
        let totalFrames = project.clips.reduce(0) { current, clip in
            let end = clip.end.isFinite ? max(0, clip.end) : 0
            return max(current, Int64((end * Double(rate.numerator) / Double(rate.denominator)).rounded()))
        }
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<xmeml version=\"5\">\n  <sequence id=\"zsir_\(xmlEscape(projectID))\">\n"
        xml += "    <name>\(xmlEscape(title.isEmpty ? "Untitled" : title))</name>\n    <duration>\(totalFrames)</duration>\n    \(rateXML(rate))\n    <format><samplecharacteristics><width>\(project.width)</width><height>\(project.height)</height><pixelaspectratio>square</pixelaspectratio></samplecharacteristics></format>\n    <media>\n"
        for kind in ["video", "audio"] {
            xml += "      <\(kind)>\n"
            let tracks = (kind == "video" ? sidecar.timeline.tracks.filter { $0.kind == "video" } : sidecar.timeline.tracks.filter { $0.kind == "audio" }).sorted { $0.index < $1.index }
            for track in tracks {
                xml += "        <track>\n"
                let nativeClips = project.clips.filter { $0.trackID.uuidString.lowercased() == track.id.replacingOccurrences(of: "trk_", with: "") }
                    .sorted { $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start < $1.start }
                for clip in nativeClips {
                    guard let assetID = clip.assetID else { continue }
                    let key = "med_\(assetID.uuidString.lowercased())"
                    guard let media = mediaByID[key] else { throw Failure.missingMedia(assetID.uuidString) }
                    let startSeconds = clip.start.isFinite ? max(0, clip.start) : 0
                    let endSeconds = clip.end.isFinite ? max(startSeconds, clip.end) : startSeconds
                    let sourceSeconds = clip.sourceStart.isFinite ? max(0, clip.sourceStart) : 0
                    let mediaRate = media.frameRate
                    let start = Int64((startSeconds * Double(rate.numerator) / Double(rate.denominator)).rounded())
                    let end = Int64((endSeconds * Double(rate.numerator) / Double(rate.denominator)).rounded())
                    let sourceStart = Int64((sourceSeconds * Double(mediaRate.numerator) / Double(mediaRate.denominator)).rounded())
                    let sourceDuration = max(1, Int64(((endSeconds - startSeconds) * max(0.001, abs(clip.speed)) * Double(mediaRate.numerator) / Double(mediaRate.denominator)).rounded()))
                    let mediaDuration = max(1, media.durationFrames)
                    let mediaRateXML = rateXML(mediaRate, indent: "            ")
                    let mediaFileRateXML = rateXML(mediaRate, indent: "")
                    xml += "          <clipitem id=\"clip_\(clip.id.uuidString.lowercased())\">\n"
                    xml += "            <name>\(xmlEscape(media.name))</name>\n            <duration>\(mediaDuration)</duration>\n            \(mediaRateXML)\n"
                    xml += "            <start>\(start)</start>\n            <end>\(max(start + 1, end))</end>\n            <in>\(sourceStart)</in>\n            <out>\(sourceStart + sourceDuration)</out>\n"
                    xml += "            <sourcetrack><mediatype>\(kind)</mediatype><trackindex>\(track.index + 1)</trackindex></sourcetrack>\n"
                    xml += "            <file id=\"file_\(media.id)\"><name>\(xmlEscape(media.name))</name><duration>\(mediaDuration)</duration>\(mediaFileRateXML)<pathurl>\(xmlEscape(URL(fileURLWithPath: media.path).absoluteString))</pathurl></file>\n"
                    if let linkID = clip.linkID, let linked = project.clips.first(where: { $0.id != clip.id && $0.linkID == linkID }) {
                        let linkedKind = linked.kind == .audio ? "audio" : "video"
                        let linkedTracks = linked.kind == .audio ? project.audioTracks : project.videoTracks
                        let linkedIndex = linkedTracks.firstIndex(where: { $0.id == linked.trackID }).map { $0 + 1 } ?? 1
                        xml += "            <link><linkclipref>clip_\(clip.id.uuidString.lowercased())</linkclipref><linkclipref>clip_\(linked.id.uuidString.lowercased())</linkclipref><mediatype>\(linkedKind)</mediatype><trackindex>\(linkedIndex)</trackindex><clipindex>1</clipindex></link>\n"
                    }
                    xml += "            <comments><masterclipid>\(xmlEscape(media.id))</masterclipid><lognote>zsir clip \(xmlEscape(clip.id.uuidString.lowercased())) project \(xmlEscape(projectID))</lognote></comments>\n          </clipitem>\n"
                }
                xml += "        </track>\n"
            }
            xml += "      </\(kind)>\n"
        }
        xml += "    </media>\n  </sequence>\n</xmeml>\n"
        return xml
    }

    private static func rationalTime(value: Int64, rate: ZsirFrameRate) -> [String: Any] {
        ["OTIO_SCHEMA": "RationalTime.1", "rate": Double(rate.numerator) / Double(rate.denominator), "value": value]
    }

    private static func range(start: Int64, duration: Int64, rate: ZsirFrameRate) -> [String: Any] {
        ["OTIO_SCHEMA": "TimeRange.1", "start_time": rationalTime(value: start, rate: rate),
         "duration": rationalTime(value: duration, rate: rate)]
    }

    private static func jsonString(_ value: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return (String(data: data, encoding: .utf8) ?? "{}") + "\n"
    }

    private static func xmlEscape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func rateXML(_ rate: ZsirFrameRate, indent: String = "    ") -> String {
        let ntsc = rate.denominator == 1001 ? "TRUE" : "FALSE"
        let timebase = Int((Double(rate.numerator) / Double(rate.denominator)).rounded())
        return "<rate>\n\(indent)  <timebase>\(timebase)</timebase>\n\(indent)  <ntsc>\(ntsc)</ntsc>\n\(indent)</rate>"
    }

}
