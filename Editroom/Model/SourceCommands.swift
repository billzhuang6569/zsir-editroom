import AppKit
import Foundation

enum EditorArea { case timeline, media, events, inspector }

extension EditorModel {
    var selectedSource: MediaAsset? {
        guard mediaSelection.count == 1, folderSelection.isEmpty, incomingSelection.isEmpty,
              let id = mediaSelection.first, let asset = project.asset(id),
              asset.kind != .image, asset.duration > 0, !media.isOffline(asset) else { return nil }
        return asset
    }

    func focusArea(_ area: EditorArea) {
        if editorArea != area { editorArea = area }
        if area == .media {
            if inspectorSection == .captions { releaseCaptions() }
            guard let asset = selectedSource else {
                endSourcePresentation()
                browser.close()
                sourcePreview.clear()
                return
            }
            if isPlaying { pause() }
            browser.open(asset, model: self)
            if sourceReviewID != browser.target?.id { sourceReviewID = browser.target?.id }
            browser.show(self)
        } else {
            endSourcePresentation()
            if contentSession.auditioning && contentSession.selection?.assetID != nil { contentSession.stop() }
            browser.stop()
            sourcePreview.clear()
        }
    }

    func leaveSource() {
        endSourcePresentation()
        if contentSession.auditioning && contentSession.selection?.assetID != nil { contentSession.stop() }
        browser.close()
        sourcePreview.clear()
        if editorArea != .timeline { editorArea = .timeline }
    }

    func finishSourceReview() {
        let id = sourceReviewID
        leaveSource()
        if let id, mediaSelection == [id] { clearMediaPicks() }
    }

    private func endSourcePresentation() {
        guard sourceReviewID != nil || beforeSourceReview != nil else { return }
        sourceReviewID = nil
        activeAgentPreviewID = nil
        defer { beforeSourceReview = nil }
        guard let previous = beforeSourceReview, inspectorSection == .content,
              !contentSession.pinned, !agentPanelOpen else { return }
        inspectorSection = previous.panel
        if previous.agent { agentPanelOpen = true }
        if previous.collapsed { PanelLayout.shared.inspectorCollapsed = true }
    }

    func showSourceDocument(_ asset: MediaAsset) {
        guard sourceReviewID == asset.id, !contentSession.pinned, !viewerOnly,
              !interview.busy, interviewMonitor == nil,
              !agentPanelOpen || interview.input.isEmpty else { return }
        let layout = PanelLayout.shared
        if beforeSourceReview == nil {
            beforeSourceReview = (inspectorSection,agentPanelOpen,layout.inspectorCollapsed)
        }
        if layout.inspectorCollapsed { layout.inspectorCollapsed = false }
        if agentPanelOpen { agentPanelOpen = false }
        if inspectorSection != .content && inspectorSection != .captions { inspectorSection = .content }
    }

    /// A short pass over the bin still previews immediately via SourcePreviewState.
    /// On a deliberate hover keep the source available while crossing to the strip.
    func reviewSource(_ asset: MediaAsset, at time:Double) {
        guard !isPlaying, !browser.playing, !contentSession.auditioning, interviewMonitor == nil,
              !interview.busy, !MagicShow.isRunning, !viewerOnly,
              asset.kind != .image, asset.duration > 0, time.isFinite,
              project.asset(asset.id)?.url == asset.url, !media.isOffline(asset),
              media.runtimes[asset.id] != nil else { return }
        browser.open(asset,model:self)
        guard browser.target?.id == asset.id else { return }
        if editorArea != .media { editorArea = .media }
        if sourceReviewID != asset.id { sourceReviewID = asset.id }
        browser.seek(time,reveal:true)
        browser.show(self)
        if inspectorSection == .captions && !contentSession.pinned { releaseCaptions() }
        showSourceDocument(asset)
    }

    /// Accepting a source edit is explicit. Merely moving across the bin
    /// must not replace a multiple selection or change an Agent request.
    func focusSourceControls() {
        guard let id = sourceReviewID, browser.target?.id == id, project.asset(id) != nil else { return }
        if mediaSelection != [id] || !folderSelection.isEmpty || !incomingSelection.isEmpty {
            mediaSelection = [id]
            folderSelection = []
            incomingSelection = []
            selection = []
        }
        if editorArea != .media { editorArea = .media }
    }

    func seekSourceWord(_ word:ContentDocument.Word, assetID:UUID) {
        guard let asset = project.asset(assetID), !media.isOffline(asset),
              asset.kind != .image, media.runtimes[assetID] != nil else {
            contentSession.message = ui("素材离线，请重新链接","Relink the source to continue")
            return
        }
        contentSession.stop()
        stopInterviewPreview()
        if isPlaying { pause() }
        browser.stop()
        browser.open(asset,model:self)
        guard browser.target?.id == assetID else { return }
        if sourceReviewID != assetID { sourceReviewID = assetID }
        focusSourceControls()
        let grid = browser.range.grid
        let i = grid.index(word.start)
        // Choose a frame inside the spoken word, not the last frame before it.
        let first = grid.time(i) + 1e-7 < word.start && grid.time(i+1) < word.end ? i+1 : i
        browser.seek(grid.time(first),reveal:true)
        browser.show(self)
    }

    var focusedOnBrowser: Bool { editorArea == .media || editorArea == .events }

    @discardableResult func performSource(_ action: ShortcutAction) -> Bool {
        switch action {
        case .zoomIn, .zoomOut, .zoomToFit, .setIn, .setOut, .clearInOut, .stepForward,
             .stepBack, .playPause, .goToStart, .goToEnd: break
        default: return false
        }
        if editorArea == .timeline { return false }
        guard editorArea == .media, let asset = project.asset(sourceReviewID) ?? selectedSource else {
            if focusedOnBrowser { browser.message = ui("请选择一段可用的视频或音频","Select an available video or audio clip") }
            return true
        }
        let state = browser
        if contentSession.auditioning { contentSession.stop() }
        state.open(asset, model:self)
        guard state.target?.id == asset.id else { return true }
        if sourceReviewID != asset.id { sourceReviewID = asset.id }
        if action == .setIn || action == .setOut || action == .clearInOut { focusSourceControls() }
        state.message = ""
        switch action {
        case .zoomIn, .zoomOut, .zoomToFit:
            state.range.setZoom(action == .zoomIn ? 2 : action == .zoomOut ? 0.5 : 0, pointer: state.pointer)
            state.show(self)
        case .playPause: state.toggle(self)
        default:
            let step = action == .stepForward ? 1 : -1
            switch action {
            case .setIn, .setOut: state.range.mark(action == .setIn)
            case .clearInOut: state.range.start = nil; state.range.end = nil
            default:
                state.stop()
                let last = state.range.grid.count - 1
                state.range.cursor = action == .goToStart ? 0 : action == .goToEnd ? last : min(last,max(0,state.range.cursor+step))
                state.range.reveal()
            }
            state.show(self)
        }
        return true
    }

    func markedPayload(id: UUID, from: Double? = nil, until: Double? = nil) -> DragPayload? {
        guard let a = project.asset(id), !media.isOffline(a),
              let file = media.playbackStamps[id] else { return nil }
        let uiRange = from == nil && until == nil ? browser.current(a,cutStamp,media) : nil
        let lower = from ?? (uiRange?.marked == true ? uiRange!.lower : 0)
        let upper = until ?? (uiRange?.marked == true ? uiRange!.upper : a.duration)
        if a.kind == .image { return from == nil && until == nil ? .asset(id) : nil }
        let p = SourcePlacement(id:id, from:lower, until:upper, stamp:cutStamp, file:file, path:a.url.path)
        guard upper <= a.duration + 1e-7, p.length(project.fps) > 0 else { return nil }
        return .marked(p)
    }

    func addSource(_ id: UUID, append: Bool = false) {
        guard let payload = markedPayload(id:id), validSourcePayload(payload, checkFile:true) else {
            importError = ui("素材离线、已变化或选段不足一帧。请检查素材和入出点。","The source changed, is offline, or the range is shorter than one frame.")
            return
        }
        focusArea(.timeline)
        if append {
            let t = project.snapFrame(project.duration), d = payloadDuration(payload)
            insert(makeClips(payload, at:t, videoTrack: project.freeTrack(.video,start:t,duration:d) ?? TrackToken.newVideo,
                             audioTrack: project.freeTrack(.audio,start:t,duration:d) ?? TrackToken.newAudio))
        } else { addAtPlayhead(payload) }
    }

    func validSourcePayload(_ payload: DragPayload, checkFile: Bool = false) -> Bool {
        guard case .marked(let p) = payload else { return true }
        guard p.stamp == cutStamp, let a = project.asset(p.id), a.url.path == p.path,
              let file = p.file, file == media.playbackStamps[p.id], !media.isOffline(a),
              p.until <= a.duration + 1e-7, p.length(project.fps) > 0 else { return false }
        return !checkFile || file == MediaStore.FileStamp(p.path)
    }

    func beginSourceDrag(_ ids: [UUID]) -> NSString {
        let token = "editroom-source:" + UUID().uuidString
        let payloads = ids.compactMap { markedPayload(id:$0) }
        browser.frozen = (token, payloads.count == ids.count ? payloads : [], ids, cutStamp)
        dragPayload = nil
        return token as NSString
    }

    func frozenSource(_ name: String) -> [DragPayload] {
        guard let data = browser.frozen, data.token == name, data.stamp == cutStamp,
              data.payloads.allSatisfy({ validSourcePayload($0) }) else { return [] }
        return data.payloads
    }
}
