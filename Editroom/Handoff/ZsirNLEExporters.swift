import AVFoundation
import Foundation

/// Deterministic, dependency-free interchange writers. They carry stable zsir identifiers in metadata
/// so a later readback can match clips without relying on display names. Unsupported native effects
/// remain in the handoff report instead of being silently flattened.
enum ZsirNLEExporters {
    static func plan(_ p: Project, profile: ZsirNLEProfile, projectID: String = "unsaved-project") -> ZsirHandoffReport {
        let roomURL = URL(fileURLWithPath: "/unsaved.room")
        let sidecar = ZsirProjectAdapter.makeSidecar(from: p, roomURL: roomURL)
        let sidecarClips = Dictionary(uniqueKeysWithValues: sidecar.timeline.clips.map { ($0.id, $0) })
        let streamLoss = audioStreamLosses(p)
        let snapshots = p.clips.sorted { $0.id.uuidString < $1.id.uuidString }.map { clip in
            var flags: [String] = []
            if clip.isReversed { flags.append("reversed") }
            if clip.isFreeze { flags.append("freeze") }
            if clip.ramp != nil { flags.append("speed_ramp") }
            if abs(clip.speed - 1) > 0.0001 { flags.append("constant_speed") }
            if clip.linkID != nil { flags.append("linked_clip") }
            if clip.transitionIn != nil { flags.append("transition_in") }
            if clip.captioned == true { flags.append("captions") }
            if clip.kind == .text { flags.append("title") }
            if clip.isTransformable, let transform = clip.transform, !transform.isIdentity { flags.append("transform") }
            if clip.grade != nil || clip.mask != nil || clip.greenScreen != nil || clip.blend != nil || clip.eq != nil || clip.voiceIsolation != nil { flags.append("effects") }
            if clip.kind == .audio || clip.kind == .video || clip.kind == .image {
                let path = p.asset(clip.assetID)?.path
                if path.map({ FileManager.default.isReadableFile(atPath: $0) && !URL(fileURLWithPath: $0).hasDirectoryPath }) != true {
                    flags.append("offline_media")
                }
            }
            if let loss = streamLoss[clip.id] { flags.append(loss) }
            if let sidecarClip = sidecarClips["clip_\(clip.id.uuidString.lowercased())"], let nativeFlags = sidecarClip.lossFlags {
                flags.append(contentsOf: nativeFlags)
            }
            flags = Array(Set(flags)).sorted()
            return ZsirHandoffClipSnapshot(id: clip.id.uuidString,
                                           startFrame: sidecarClips["clip_\(clip.id.uuidString.lowercased())"]?.startFrame ?? 0,
                                           endFrame: {
                                               guard let value = sidecarClips["clip_\(clip.id.uuidString.lowercased())"] else { return 0 }
                                               return value.startFrame + value.durationFrames
                                           }(),
                                           lossFlags: flags)
        }
        return ZsirHandoffPlanner.report(projectID: projectID, profile: profile, clips: snapshots)
    }

    /// Handoff files currently reference a whole original container. AVFoundation track IDs
    /// cannot be written as NLE source-channel indices. Check actual local sources once per
    /// plan so linked clips and clips placed by older builds receive the same protection.
    private static func audioStreamLosses(_ project: Project) -> [UUID: String] {
        var tracksByURL: [URL: [Int32]] = [:]
        var losses: [UUID: String] = [:]
        func tracks(at url: URL) -> [Int32] {
            if let ids = tracksByURL[url] { return ids }
            guard FileManager.default.isReadableFile(atPath: url.path) else { return [] }
            let ids = AVURLAsset(url: url).tracks(withMediaType: .audio).map(\.trackID)
            tracksByURL[url] = ids
            return ids
        }
        for clip in project.clips where clip.kind == .audio {
            guard let asset = project.asset(clip.assetID) else { continue }
            let original = URL(fileURLWithPath: asset.path)
            guard FileManager.default.isReadableFile(atPath: original.path) else { continue }
            let originalTracks = tracks(at: original)
            let playableTracks = asset.playablePath == nil ? originalTracks : tracks(at: asset.url)
            if let selected = clip.audioStreamID, !playableTracks.contains(selected) || originalTracks.isEmpty {
                losses[clip.id] = "audio_stream_unavailable"
            } else if originalTracks.count > 1 || playableTracks.count > 1 {
                losses[clip.id] = "audio_stream_selection"
            }
        }
        return losses
    }

    static func check(_ p: Project, profile: ZsirNLEProfile, acceptWarnings: Bool) throws {
        guard !p.clips.isEmpty, p.fps.isFinite, p.fps > 0 else { throw Failure.blocked("时间线为空或帧率无效。") }
        let report = plan(p, profile: profile)
        if let issue = report.issues.first(where: { $0.severity == .error }) {
            throw Failure.blocked(issue.message + issue.recovery)
        }
        if report.warningCount > 0 && !acceptWarnings {
            throw Failure.blocked("交接前请先确认 \(report.warningCount) 项兼容性提示。")
        }
    }

    enum Failure: LocalizedError {
        case blocked(String)
        case unsupportedProfile
        case missingMedia(String)
        case existingFile(URL)

        var errorDescription: String? {
            switch self {
            case .blocked(let reason): return reason
            case .unsupportedProfile: return "这个交接 profile 没有可用的导出器。"
            case .missingMedia(let name): return "交接素材不存在：\(name)"
            case .existingFile(let url): return "目标文件已经存在，为避免覆盖而停止：\(url.path)"
            }
        }
    }

    static func write(project: Project, title: String, profile: ZsirNLEProfile, to url: URL,
                      projectID: String = "unsaved-project", acceptWarnings: Bool = false) throws {
        try check(project, profile: profile, acceptWarnings: acceptWarnings)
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

    private static func otio(project: Project, title: String, projectID: String = "unsaved-project") throws -> String {
        let sidecar = ZsirProjectAdapter.makeSidecar(from: project,
                                                     roomURL: URL(fileURLWithPath: "\(title.isEmpty ? "Untitled" : title).room"))
        let mediaByID = Dictionary(uniqueKeysWithValues: sidecar.media.map { ($0.id, $0) })
        let clipByID = Dictionary(uniqueKeysWithValues: zip(project.clips, sidecar.timeline.clips).map { ($0.0.id, ($0.0, $0.1)) })
        let tracks = try sidecar.timeline.tracks.sorted { $0.kind == $1.kind ? $0.index < $1.index : $0.kind == "video" }
            .map { track throws -> [String: Any] in
                let trackClips = project.clips.filter {
                    $0.trackID.uuidString.lowercased() == track.id.replacingOccurrences(of: "trk_", with: "")
                }
                let clips = trackClips.sorted { (left: Clip, right: Clip) -> Bool in
                    if left.start == right.start { return left.id.uuidString < right.id.uuidString }
                    return left.start < right.start
                }
                var children: [[String: Any]] = []
                var cursor: Int64 = 0
                for clip in clips {
                    guard let pair = clipByID[clip.id] else { continue }
                    let native = pair.0, zclip = pair.1
                    if zclip.startFrame > cursor {
                        children.append(["OTIO_SCHEMA": "Gap.1", "source_range": range(start: 0, duration: zclip.startFrame - cursor, rate: sidecar.timeline.frameRate)])
                    }
                    guard let mediaID = zclip.mediaID, let media = mediaByID[mediaID] else {
                        if native.assetID != nil { throw Failure.missingMedia(native.id.uuidString) }
                        // Titles and solids have no external media reference in OTIO. Emit their
                        // occupied range as an explicit gap so later clips keep their timeline position.
                        children.append(["OTIO_SCHEMA": "Gap.1", "source_range": range(start: 0, duration: zclip.durationFrames, rate: sidecar.timeline.frameRate)])
                        cursor = max(cursor, zclip.startFrame + zclip.durationFrames)
                        continue
                    }
                    let sourceRate = zclip.sourceFrameRate ?? media.frameRate
                    let timelineSeconds = Double(zclip.durationFrames)
                        * Double(sidecar.timeline.frameRate.denominator)
                        / Double(sidecar.timeline.frameRate.numerator)
                    let sourceFrames = timelineSeconds
                        * Double(max(0.001, abs(native.speed)))
                        * Double(sourceRate.numerator)
                        / Double(sourceRate.denominator)
                    let sourceDuration = max(1, Int64(sourceFrames.rounded()))
                    var effects: [[String: Any]] = []
                    if native.isFreeze {
                        effects.append(["OTIO_SCHEMA": "FreezeFrame.1", "name": "", "effect_name": "FreezeFrame", "enabled": true, "time_scalar": 0])
                    } else if abs(native.speed - 1) > 0.0001 {
                        effects.append(["OTIO_SCHEMA": "LinearTimeWarp.1", "name": "", "effect_name": "LinearTimeWarp", "enabled": true, "time_scalar": native.speed])
                    }
                    var metadata: [String: Any] = ["clip_id": zclip.id, "occurrence_id": zclip.occurrenceID,
                                                    "media_id": media.id, "track_id": zclip.trackID,
                                                    "timeline_start_frame": zclip.startFrame,
                                                    "timeline_duration_frames": zclip.durationFrames]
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
                                    "metadata": ["zsir": ["project_id": projectID, "schema": "tancut/otio.v1"]],
                                    "tracks": ["OTIO_SCHEMA": "Stack.1", "children": tracks]]
        return try jsonString(root)
    }

    private static func xmeml(project: Project, title: String, projectID: String = "unsaved-project") throws -> String {
        let sidecar = ZsirProjectAdapter.makeSidecar(from: project,
                                                     roomURL: URL(fileURLWithPath: "\(title.isEmpty ? "Untitled" : title).room"))
        let mediaByID = Dictionary(uniqueKeysWithValues: sidecar.media.map { ($0.id, $0) })
        let rate = sidecar.timeline.frameRate
        let totalFrames: Int64 = project.clips.reduce(Int64(0)) { current, clip in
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
                    xml += "            <sourcetrack><mediatype>\(kind)</mediatype><trackindex>1</trackindex></sourcetrack>\n"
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

    /// Audio clips that the FCPXML writer folds into a linked video asset-clip. Readback uses the
    /// same set so a legitimate merged audio item is not reported as missing.
    static func consumedLinkedAudioIDs(_ project: Project) -> Set<UUID> {
        var consumed = Set<UUID>()
        let audioClips = project.clips.filter { $0.kind == .audio }
        for video in project.clips where video.kind == .video {
            guard let link = video.linkID, let assetID = video.assetID,
                  let audio = audioClips.first(where: {
                      $0.linkID == link && $0.assetID == assetID && !consumed.contains($0.id)
                          && abs($0.start - video.start) < 1e-4
                          && abs($0.duration - video.duration) < 1e-4
                          && abs($0.sourceStart - video.sourceStart) < 1e-4
                          && abs($0.speed - video.speed) < 1e-4
                          && $0.playsBackwards == video.playsBackwards
                          && !$0.isFreeze && !video.isFreeze
                  }) else { continue }
            consumed.insert(audio.id)
        }
        return consumed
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
