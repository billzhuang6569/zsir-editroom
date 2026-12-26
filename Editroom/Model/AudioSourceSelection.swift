import AVFoundation
import Foundation

/// An AVPlayer that receives exactly one audio track. Keep the track on its
/// original source clock so the filmstrip and transcript keep their positions.
enum SourceAudioPlayback {
    static func item(_ runtime: MediaRuntime, streamID: Int32?, duration: Double) -> AVPlayerItem? {
        guard let sound = runtime.audioRuntime(streamID), let track = sound.audioTrack,
              duration.isFinite, duration > 0 else { return nil }
        let end = CMTime(seconds: duration, preferredTimescale: 600_000)
        let range = CMTimeRangeGetIntersection(sound.audioRange, otherRange: CMTimeRange(start: .zero, end: end))
        guard range.isValid, range.duration > .zero else { return nil }
        let timeline = AVMutableComposition()
        guard let output = timeline.addMutableTrack(withMediaType: .audio,
                                                    preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        do {
            try output.insertTimeRange(range, of: track, at: range.start)
        } catch { return nil }
        if range.end < end {
            output.insertEmptyTimeRange(CMTimeRange(start: range.end, end: end))
        }
        return AVPlayerItem(asset: timeline)
    }
}

struct SourceAudioEdition: Codable, Equatable {
    var captions: SourceCaptions?
    var source: TranscriptSource?
    var breaks: ContentBreak.Map?

    var isEmpty: Bool { captions == nil && source == nil && breaks == nil }
}

extension Project {
    /// Move the full editable manuscript with its stream, including partial
    /// drafts and review notes that aren't eligible for the reuse archive.
    mutating func activateSourceAudioEdition(_ assetID: UUID, from former: Int32?, to id: Int32) {
        let active = SourceAudioEdition(captions: sourceCaptions?[assetID],
                                        source: transcriptSources?[assetID], breaks: sourceBreaks?[assetID])
        var all = inactiveSourceAudioEditions ?? [:]
        var editions = all[assetID] ?? [:]
        if let former { editions[former] = active.isEmpty ? nil : active }
        let destination = editions.removeValue(forKey: id)
        all[assetID] = editions.isEmpty ? nil : editions
        inactiveSourceAudioEditions = all.isEmpty ? nil : all

        var captions = sourceCaptions ?? [:]
        captions[assetID] = destination?.captions
        sourceCaptions = captions.isEmpty ? nil : captions
        var sources = transcriptSources ?? [:]
        sources[assetID] = destination?.source
        transcriptSources = sources.isEmpty ? nil : sources
        var breaks = sourceBreaks ?? [:]
        breaks[assetID] = destination?.breaks
        sourceBreaks = breaks.isEmpty ? nil : breaks
    }
}

extension EditorModel {
    func audioOccurrenceTranscript(_ clip: Clip) -> Transcript? {
        clip.assetID.flatMap { media.transcript($0, audioStreamID: clip.audioStreamID) }
    }

    private func effectiveAudioStreamID(_ id: Int32?, assetID: UUID) -> Int32? {
        id ?? media.runtimes[assetID]?.audioStreams.first?.id
    }

    func defaultAudioStreamID(for asset: MediaAsset) -> Int32? {
        effectiveAudioStreamID(asset.audioStreamID, assetID: asset.id)
    }

    func isActiveSourceAudio(_ clip: Clip, asset: MediaAsset) -> Bool {
        clip.assetID == asset.id && effectiveAudioStreamID(clip.audioStreamID, assetID: asset.id) == defaultAudioStreamID(for: asset)
    }

    func sourceAudioEdition(for clip: Clip, in p: Project) -> SourceAudioEdition? {
        guard let asset = p.asset(clip.assetID) else { return nil }
        if isActiveSourceAudio(clip, asset: asset) {
            let active = SourceAudioEdition(captions: p.sourceCaptions?[asset.id],
                                            source: p.transcriptSources?[asset.id], breaks: p.sourceBreaks?[asset.id])
            return active.isEmpty ? nil : active
        }
        guard let stream = effectiveAudioStreamID(clip.audioStreamID, assetID: asset.id) else { return nil }
        return p.inactiveSourceAudioEditions?[asset.id]?[stream]
    }

    func audioStreamIsMissing(_ clip: Clip) -> Bool {
        guard clip.kind == .audio, let assetID = clip.assetID,
              let runtime = media.runtimes[assetID] else { return false }
        return runtime.audioRuntime(clip.audioStreamID)?.audioTrack == nil
    }

    /// Selecting a linked picture includes its sound. Locked sound remains
    /// visible in Details but is never in the editable target set.
    var selectedAudioOccurrences: [Clip] {
        let targets = project.linked(selection)
        return project.clips.filter { $0.kind == .audio && $0.playsSource && targets.contains($0.id) }
    }

    func audioOccurrenceIsEditable(_ clip: Clip) -> Bool {
        !project.isLocked(clip.trackID) && !(edits.locks[cutStamp.slot]?.contains(clip.id) ?? false)
            && !(clip.captioned == true && edits.subtitleLocks.contains(cutStamp.slot))
    }

    var canChangeAudioStream: Bool { !cutInFlight && !cutRecoveryPending && !captionRecognitionActive }

    @discardableResult
    func setSourceAudioStream(_ id: Int32, assetID: UUID) -> Bool {
        guard canChangeAudioStream, let asset = project.asset(assetID),
              let runtime = media.runtimes[assetID], runtime.audioRuntime(id)?.audioTrack != nil else { return false }
        let previous = defaultAudioStreamID(for: asset)
        if previous == id { return true }
        browser.stop()
        contentSession.stop()
        mutate { p in
            guard let index = p.assets.firstIndex(where: { $0.id == assetID }) else { return }
            p.activateSourceAudioEdition(assetID, from: previous, to: id)
            p.assets[index].audioStreamID = id
        }
        return project.asset(assetID)?.audioStreamID == id
    }

    @discardableResult
    func setSelectedAudioStream(_ id: Int32, assetID: UUID, expectedClips: Set<UUID>? = nil) -> Bool {
        guard canChangeAudioStream, let asset = project.asset(assetID),
              let runtime = media.runtimes[assetID], let sound = runtime.audioRuntime(id),
              sound.audioTrack != nil else { return false }
        let targets = selectedAudioOccurrences.filter { $0.assetID == assetID && audioOccurrenceIsEditable($0) }
        let ids = Set(targets.map(\.id))
        guard !ids.isEmpty, expectedClips == nil || expectedClips == ids else { return false }
        let range = sound.audioRange
        guard targets.allSatisfy({ clip in
            let start = clip.playsBackwards ? asset.duration - clip.sourceStart - clip.sourceLength : clip.sourceStart
            return min(start + clip.sourceLength, range.end.seconds) > max(start, range.start.seconds)
        }) else { return false }
        let changes = Set(targets.filter { runtime.audioRuntime($0.audioStreamID)?.audioTrack?.trackID != id }.map(\.id))
        if changes.isEmpty { return true }
        browser.stop()
        contentSession.stop()
        mutate { p in
            for index in p.clips.indices where changes.contains(p.clips[index].id) {
                p.clips[index].audioStreamID = id
            }
        }
        return changes.allSatisfy { project.clip($0)?.audioStreamID == id }
    }
}
