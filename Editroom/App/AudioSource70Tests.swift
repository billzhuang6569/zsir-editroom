import AVFoundation
import SwiftUI

extension SelfTest {
    static func verifyAudioSource70(_ fixture: URL, snapshotDirectory: URL? = nil) async throws {
        let media = MediaStore(audioCacheDirectory: fixture.deletingLastPathComponent(), warmImportedMedia: false)
        let model = EditorModel(slot: UUID().uuidString, background: true, auditionMedia: media)
        guard var asset = await media.importFile(fixture), let runtime = media.runtimes[asset.id],
              runtime.audioStreams.count == 2, asset.kind == .video else {
            throw MCPToolError("Expected the synthetic two-stream video")
        }
        let firstTrack = runtime.audioStreams[0]
        let secondTrack = runtime.audioStreams[1]
        let english = firstTrack.id, chinese = secondTrack.id
        let assetID = asset.id
        asset.audioStreamID = nil
        let word = Transcript.Word(start: 2, end: 2.6, text: "Corrected English")
        let statement = SpeechCue(words: [word], edited: true)
        let baseSheet = SourceCaptions(cues: [statement], partial: true)
        let baseBreaks: ContentBreak.Map = ["\(assetID.uuidString):fixture": [.init(offset: 2, kind: .line)]]
        let baseKey = TranscriptSource(digest: "synthetic", audio: "track:\(english):all", language: "en")

        var p = Project()
        let link = UUID()
        let videoTrack = p.videoTracks[0].id
        let audioTrack = p.audioTracks[0].id
        let picture = Clip(trackID: videoTrack, kind: .video, assetID: assetID, start: 0, duration: 5, linkID: link)
        var original = Clip(trackID: audioTrack, kind: .audio, assetID: assetID, start: 0, duration: 5, linkID: link)
        original.captioned = true
        original.captionSheet = [statement]
        original.captionTake = CaptionTake(id: UUID(), words: [word])
        let sibling = Clip(trackID: audioTrack, kind: .audio, assetID: assetID, start: 8, duration: 5)
        let locked = Clip(trackID: p.audioTracks[1].id, kind: .audio, assetID: assetID, start: 8, duration: 5)
        p.audioTracks[1].locked = true
        p.assets = [asset]
        p.clips = [picture, original, sibling, locked]
        p.sourceCaptions = [assetID: baseSheet]
        p.sourceBreaks = [assetID: baseBreaks]
        p.transcriptSources = [assetID: baseKey]
        model.mutate { $0 = p }
        let initialClips = model.project.clips
        model.mediaSelection = [assetID]
        model.focusArea(.media)
        model.browser.seek(2, reveal: true)
        model.browser.range.mark(true)
        let initialRange = model.browser.range
        try verifyStudio(model.defaultAudioStreamID(for: asset) == english &&
                         runtime.audioRuntime(original.audioStreamID)?.audioTrack?.trackID == english,
                         "a legacy source and legacy placed clips resolve to the first physical stream")

        try verifyStudio(model.setSourceAudioStream(chinese, assetID: assetID) &&
                         model.project.clips == initialClips && model.browser.range == initialRange &&
                         model.browser.target?.audioStreamID == chinese &&
                         model.project.sourceCaptions?[assetID] == nil &&
                         model.project.sourceBreaks?[assetID] == nil &&
                         model.project.transcriptSources?[assetID] == nil,
                         "default changes preserve legacy instances and I/O marks and isolate source editions")
        let fresh = model.makeClips(.asset(assetID), at: 14, videoTrack: videoTrack, audioTrack: audioTrack)
        try verifyStudio(fresh.first(where: { $0.kind == .audio })?.audioStreamID == chinese &&
                         runtime.audioRuntime(model.project.clip(original.id)?.audioStreamID)?.audioTrack?.trackID == english,
                         "new placements take the source default while old clips remain on first audio")

        guard let chosen = SourceAudioPlayback.item(runtime, streamID: chinese, duration: asset.duration) else {
            throw MCPToolError("Could not compose selected source audio")
        }
        let auditionTracks = try await chosen.asset.loadTracks(withMediaType: .audio)
        guard auditionTracks.count == 1, let auditionTrack = auditionTracks.first else {
            throw MCPToolError("Source preview did not isolate one stream")
        }
        let segments = try await auditionTrack.load(.segments).compactMap { $0 as? AVCompositionTrackSegment }
        try verifyStudio(segments.contains { !$0.isEmpty && $0.sourceTrackID == chinese },
                         "source preview audio composition contains only the selected second physical stream")

        if let snapshotDirectory {
            try await studioSnapshot(SourceShelf(model: model, browser: model.browser, width: 320, short: false,
                                                  zoom: .constant(nil)).background(Theme.panel), width: 320, height: 102,
                                     url: snapshotDirectory.appendingPathComponent("source-audio-70.jpg"))
        }
        model.undo()
        try verifyStudio(model.project.asset(assetID)?.audioStreamID == nil &&
                         model.project.sourceCaptions?[assetID] == baseSheet &&
                         model.project.sourceBreaks?[assetID] == baseBreaks &&
                         model.project.transcriptSources?[assetID] == baseKey,
                         "one undo restores the legacy source default and its full editable edition")
        model.redo()
        try verifyStudio(model.project.asset(assetID)?.audioStreamID == chinese && model.project.clips == initialClips,
                         "redo restores the new source default with no changes to placed clips")

        let alternateSheet = SourceCaptions(cues: [SpeechCue(words: [.init(start: 2, end: 2.6, text: "校对中文")])],
                                            partial: false)
        model.mutate { $0.sourceCaptions = [assetID: alternateSheet] }
        try verifyStudio(model.setSourceAudioStream(english, assetID: assetID) &&
                         model.project.sourceCaptions?[assetID] == baseSheet &&
                         model.project.sourceBreaks?[assetID] == baseBreaks &&
                         model.project.transcriptSources?[assetID] == baseKey,
                         "picking the first physical stream restores its partial manuscript, notes and verified identity")
        try verifyStudio(model.setSourceAudioStream(chinese, assetID: assetID) &&
                         model.project.sourceCaptions?[assetID] == alternateSheet,
                         "picking the second stream restores only that stream's edits")
        if let snapshotDirectory {
            try await studioSnapshot(CaptionCoverageStrip(model:model,source:assetID,showsObject:true)
                .padding(.horizontal,10).frame(width:340,height:36).background(Theme.panel),width:340,height:36,
                url:snapshotDirectory.appendingPathComponent("caption-version-70.jpg"))
        }
        let saved = try JSONEncoder().encode(model.project)
        let reopened = try JSONDecoder().decode(Project.self, from: saved)
        try verifyStudio(reopened == model.project, "stream defaults and both source editions survive save and reopen")

        model.focusArea(.timeline)
        model.selection = [picture.id, locked.id]
        try verifyStudio(!model.setSelectedAudioStream(chinese, assetID: assetID, expectedClips: [sibling.id]),
                         "a stale selection cannot switch a different occurrence")
        try verifyStudio(model.setSelectedAudioStream(chinese, assetID: assetID, expectedClips: [original.id]),
                         "the linked sound of a selected picture is an editable target")
        var expected = initialClips
        if let i = expected.firstIndex(where: { $0.id == original.id }) { expected[i].audioStreamID = chinese }
        try verifyStudio(model.project.clips == expected &&
                         model.project.asset(assetID)?.audioStreamID == chinese,
                         "instance switching preserves exact caption sheets, links, timing, and locked or unselected clips")

        if let snapshotDirectory {
            try await studioSnapshot(InspectorView(model: model), width: 320, height: 490,
                                     url: snapshotDirectory.appendingPathComponent("timeline-audio-70.jpg"))
        }
        model.undo()
        try verifyStudio(model.project.clips == initialClips && model.project.sourceCaptions?[assetID] == alternateSheet,
                         "undo restores the timeline occurrence's stream without changing the source edition")
        model.redo()
        try verifyStudio(model.project.clips == expected, "redo changes the selected occurrence only")

        let previous = model.project
        try verifyStudio(!model.setSourceAudioStream(Int32.max, assetID: assetID) && model.project == previous,
                         "unavailable stream IDs cannot be chosen")
        model.mutate { edit in
            if let i = edit.index(of: original.id) { edit.clips[i].audioStreamID = Int32.max }
        }
        try verifyStudio(model.project.clip(original.id).map(model.audioStreamIsMissing) == true &&
                         SourceAudioPlayback.item(runtime, streamID: Int32.max, duration: asset.duration) == nil,
                         "a missing saved stream is identified without silently substituting another track")
        model.undo()
        let originalTimeline = model.cutStamp.slot
        model.addTimeline()
        try verifyStudio(model.cutStamp.slot != originalTimeline &&
                         model.setSourceAudioStream(english, assetID: assetID),
                         "another timeline can change the shared source default")
        model.switchTimeline(originalTimeline)
        try verifyStudio(model.project.clips == expected &&
                         model.project.asset(assetID)?.audioStreamID == english,
                         "a parked timeline retains its own clip streams when the shared default changes")
        model.undo()
        try verifyStudio(model.project.clips == initialClips &&
                         model.project.asset(assetID)?.audioStreamID == english &&
                         model.project.sourceCaptions?[assetID] == baseSheet &&
                         model.project.sourceBreaks?[assetID] == baseBreaks,
                         "undo in a parked timeline retains a source edition updated on a different timeline")
        model.leaveSource()
    }
}
