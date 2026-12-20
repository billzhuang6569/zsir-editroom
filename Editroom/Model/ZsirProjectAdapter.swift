import Foundation

/// Maps the native Editroom project to the small, stable-ID zsir sidecar model.
/// Existing sidecar IDs are retained so rebuilding metadata never renames an entity.
enum ZsirProjectAdapter {
    static func makeSidecar(from project: Project, roomURL: URL, existing: ZsirSidecar? = nil) -> ZsirSidecar {
        let projectID = existing?.projectID ?? prefixed("prj", UUID())
        let timelineID = existing?.timeline.id ?? prefixed("tl", UUID())
        let frameRate = ZsirFrameRate.forEditroomFPS(project.fps)
        let roomFile = roomURL.lastPathComponent
        let allTracks = project.videoTracks.enumerated().map { (index, track) in
            ZsirTrack(id: prefixed("trk", track.id), kind: "video", index: index,
                      name: track.name, muted: track.muted, hidden: track.hidden, locked: track.locked)
        } + project.audioTracks.enumerated().map { (index, track) in
            ZsirTrack(id: prefixed("trk", track.id), kind: "audio", index: index,
                      name: track.name, muted: track.muted, hidden: track.hidden, locked: track.locked)
        }
        let media = project.assets.map { asset in
            let mediaRate = ZsirFrameRate.forEditroomFPS(asset.fps)
            return ZsirMedia(id: prefixed("med", asset.id), path: asset.path, relativePath: asset.relativePath,
                             name: asset.name, kind: asset.kind.rawValue,
                             durationFrames: positiveFrames(asset.duration, at: mediaRate), width: asset.width, height: asset.height,
                             frameRate: mediaRate)
        }
        let clips = project.clips.map { clip in
            let mediaRate = clip.assetID.flatMap { id in project.assets.first { $0.id == id }?.fps }
                .map(ZsirFrameRate.forEditroomFPS) ?? frameRate
            let startFrame = frames(clip.start, at: frameRate)
            let endFrame = frames(clip.end, at: frameRate)
            var lossFlags: [String] = []
            if clip.isReversed { lossFlags.append("reversed") }
            if clip.isFreeze { lossFlags.append("freeze") }
            if clip.ramp != nil { lossFlags.append("speed_ramp") }
            if clip.linkID != nil { lossFlags.append("linked_clip") }
            if clip.transitionIn != nil { lossFlags.append("transition_in") }
            return ZsirClip(id: prefixed("clip", clip.id), occurrenceID: prefixed("occ", clip.id),
                            trackID: prefixed("trk", clip.trackID), mediaID: clip.assetID.map { prefixed("med", $0) },
                            kind: clip.kind.rawValue, startFrame: startFrame,
                            durationFrames: max(1, endFrame - startFrame), sourceStartFrame: frames(clip.sourceStart, at: mediaRate),
                            sourceFrameRate: mediaRate, speed: clip.speed, enabled: true,
                            lossFlags: lossFlags.isEmpty ? nil : lossFlags)
        }
        let timeline = ZsirTimeline(id: timelineID, width: project.width, height: project.height,
                                    frameRate: frameRate, tracks: allTracks, clips: clips)
        let multicamGroups = project.multicamGroups?.map { group in
            ZsirMulticamGroup(id: prefixed("mc", group.id), name: group.name,
                              referenceAssetID: prefixed("med", group.referenceAssetID),
                              members: group.members.map { member in
                                  ZsirMulticamGroup.Member(assetID: prefixed("med", member.assetID),
                                                           offsetMilliseconds: member.offsetMilliseconds,
                                                           confidence: member.confidence, status: member.status)
                              })
        }
        return ZsirSidecar(projectID: projectID, roomFile: roomFile, timeline: timeline,
                           media: media, revisions: existing?.revisions ?? [], handoffs: existing?.handoffs ?? [],
                           multicamGroups: multicamGroups)
    }

    private static func prefixed(_ prefix: String, _ id: UUID) -> String { "\(prefix)_\(id.uuidString.lowercased())" }

    private static func frames(_ seconds: Double, at frameRate: ZsirFrameRate) -> Int64 {
        guard seconds.isFinite else { return 0 }
        let value = seconds * Double(frameRate.numerator) / Double(frameRate.denominator)
        guard value.isFinite else { return 0 }
        let rounded = value.rounded()
        if rounded >= Double(Int64.max) { return Int64.max }
        if rounded <= Double(Int64.min) { return Int64.min }
        return Int64(rounded)
    }

    private static func positiveFrames(_ seconds: Double, at frameRate: ZsirFrameRate) -> Int64 {
        max(1, frames(seconds, at: frameRate))
    }
}

private extension ZsirFrameRate {
    static func forEditroomFPS(_ fps: Double) -> ZsirFrameRate {
        let known: [(Double, Int64, Int64)] = [
            (23.976, 24000, 1001), (29.97, 30000, 1001), (59.94, 60000, 1001), (119.88, 120000, 1001),
            (24, 24, 1), (25, 25, 1), (30, 30, 1), (50, 50, 1), (60, 60, 1), (100, 100, 1), (120, 120, 1)
        ]
        guard fps.isFinite, fps > 0 else { return ZsirFrameRate(numerator: 30) }
        if let match = known.min(by: { abs($0.0 - fps) < abs($1.0 - fps) }), abs(match.0 - fps) < 0.01 {
            return ZsirFrameRate(numerator: match.1, denominator: match.2)
        }
        let numerator = Int64((fps * 1000).rounded())
        return ZsirFrameRate(numerator: max(numerator, 1), denominator: 1000)
    }
}
