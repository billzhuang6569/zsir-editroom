import AppKit
import AVFoundation
import Combine
import WebKit

@MainActor
final class ContentSession: ObservableObject {
    struct Plan {
        let id: String
        let base: Project
        let selection: ContentSelection
        let operation: ContentEdit
        let draft: String?
    }
    var plan: Plan?
    var markedPlan:(id:String,source:SourcePlacement,at:Double,output:Project,clips:[Clip])?
    @Published private(set) var document = ContentDocument(Project(), assetID: nil) { _ in nil }
    @Published var pinned = false
    @Published var following = true
    @Published var selection: ContentSelection?
    @Published var search = false
    @Published var query = ""
    @Published var matches = 0
    @Published var matchIndex = 0
    @Published var shelfOpen = false
    let floating = ContentFloatingState()
    @Published var message = ""
    @Published var auditioning = false
    @Published var fontSize = 15
    var scroll: [String: Double] = [:]
    var ticket = UUID().uuidString
    var requestReveal = false
    weak var webView: WKWebView?
    var caretActive = false

    func copyQuote() {
        guard let selection, let range = try? selection.checked(in:document) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(document.copyText(range), forType:.string)
    }
    let dragFeedback = ContentDragFeedback()
    private var auditionTask: Task<Void, Never>?
    private var player: AVPlayer?
    private weak var previewModel: EditorModel?
    private var timelinePreview = false
    var activeIndex = -1
    var selectionIndices: [Int]? {
        guard let s = selection, let r = try? s.checked(in: document) else { return nil }
        return [r.lowerBound, r.upperBound - 1]
    }

    func reset() {
        stop()
        pinned = false
        caretActive = false
        shelfOpen = false
        floating.anchor = nil
        floating.insertion = nil
        search = false
        matches = 0
        matchIndex = 0
        selection = nil
        plan = nil;markedPlan = nil
        scroll = [:]
        message = ""
        query = ""
        document = ContentDocument(Project(), assetID: nil) { _ in nil }
        ticket = UUID().uuidString
    }

    func load(_ doc: ContentDocument, select: ContentSelection? = nil) {
        if document.key != doc.key {
            caretActive = false
            stop()
            selection = nil
            message = ""
            query = ""
            shelfOpen = false
            search = false
            matches = 0
            matchIndex = 0
        }
        if let select {
            selection = select
            requestReveal = true
        } else if let s = selection, (try? s.checked(in: doc)) == nil {
            selection = nil
            stop()
        }
        if selection == nil || select != nil { floating.anchor = nil }
        activeIndex = -1
        ticket = UUID().uuidString
        document = doc
    }

    func choose(_ r: Range<Int>?) {
        stop()
        message = ""
        floating.anchor = nil
        selection = r.map { ContentSelection(document, $0) }
    }

    func clearSelection() {
        guard selection != nil || caretActive else { return }
        choose(nil)
        webView?.evaluateJavaScript("contentEditor.clear(false)")
    }

    func findNext(_ step: Int) {
        webView?.callAsyncJavaScript("contentEditor.search(q,step)", arguments: ["q":query,"step":step],
                                     in:nil, in:.page, completionHandler:nil)
    }

    func stop() {
        auditionTask?.cancel()
        auditionTask = nil
        player?.pause()
        player = nil
        if timelinePreview { previewModel?.pause() }
        else if auditioning, let model = previewModel {
            if let id = model.sourceReviewID, id == model.browser.target?.id {
                model.browser.show(model)
            } else { model.sourcePreview.clear() }
        }
        previewModel = nil
        timelinePreview = false
        if auditioning { auditioning = false }
    }

    func audition(_ model: EditorModel) {
        if auditioning { stop(); return }
        guard let s = selection else { return }
        model.pause()
        previewModel = model
        if let id = s.assetID, let asset = model.project.asset(id) {
            guard !model.media.isOffline(asset) else { message = ui("素材离线，请先重新链接","Relink this media to play it."); return }
            guard model.transcriptReuse.canRead(asset,in:model.project) else {
                message = ui("尚未确认素材与文稿一致，请稍后重试或重新链接。","Media not verified against this transcript. Retry or relink.")
                return
            }
            model.browser.stop()
            guard let runtime = model.media.runtimes[id],
                  let item = SourceAudioPlayback.item(runtime, streamID: asset.audioStreamID, duration: asset.duration) else {
                message = ui("所选音轨不可用","The selected audio stream is unavailable.")
                return
            }
            item.forwardPlaybackEndTime = CMTime(seconds: s.end, preferredTimescale: 60000)
            let av = AVPlayer(playerItem: item)
            if TestRuntime.silent { av.isMuted = true }
            player = av
            av.seek(to: CMTime(seconds: s.start, preferredTimescale: 60000),
                    toleranceBefore: .zero, toleranceAfter: .zero)
            av.play()
        } else {
            guard s.assetID == nil else { return }
            timelinePreview = true
            model.seek(to: s.start)
            model.play()
        }
        auditioning = true
        auditionTask = Task { [weak self, weak model] in
            let limit = Date().addingTimeInterval(s.length + 8)
            while !Task.isCancelled, let self, let model, !model.isBackground, Date() < limit {
                if let av = self.player, let asset = model.project.asset(s.assetID) {
                    let t = av.currentTime().seconds
                    if av.currentItem?.status == .failed { self.message = ui("此素材无法试听","This source could not be played."); break }
                    if model.isPlaying || t >= s.end - 0.01 { break }
                    if t.isFinite, t >= s.start - 0.01 {
                        if model.sourceReviewID == asset.id { model.browser.seek(t,reveal:true) }
                        let note = ui("选段预览","Selection preview")
                        if asset.kind == .video { model.sourcePreview.show(asset, at:t, media:model.media, note:note) }
                        else { model.sourcePreview.label(asset,at:t,note:note) }
                    }
                } else if !model.isPlaying || model.playhead >= s.end || model.playhead < s.start - 0.1 { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            if !Task.isCancelled { self?.stop() }
        }
    }
}

extension EditorModel {
    /// During a reopen the transcript can be on disk before AVFoundation has
    /// restored the audio runtime. Both inspectors must see the same words.
    func contentTranscript(_ asset: MediaAsset) -> Transcript? {
        media.transcript(asset.id, audioStreamID:asset.audioStreamID) ?? Transcripts.shared.transcript(for:asset.url, audioStreamID:asset.audioStreamID)
    }

    func contentDocument(_ id: UUID?, project p: Project? = nil) -> ContentDocument {
        let document = p ?? project
        // Live and proposed edits must resolve an omitted clip stream as the
        // first stream. Only the usage marks depend on the new trim points.
        let sheet = document.asset(id).map { asset in
            sourceCaptionCache.resolve(asset,in:document,raw:contentTranscript(asset),
                firstStream:media.runtimes[asset.id]?.audioStreams.first?.id).0
        }
        return ContentDocument(document, assetID:id, sourceSheet:sheet, streamSheet:{ [self] in
            sourceAudioEdition(for:$0,in:document)?.captions
        }, transcript:contentTranscript)
    }

    func refreshContent() {
        let session = contentSession
        if session.pinned, let asset = session.document.assetID, project.asset(asset) == nil { session.pinned = false }
        session.load(contentDocument(documentSourceID))
    }

    func revealContent(_ doc: ContentDocument, _ s: ContentSelection) {
        PanelLayout.shared.inspectorCollapsed = false
        captionSelection = []
        captionsFocused = false
        contentSession.pinned = true
        contentSession.load(doc, select: s)
        inspectorSection = .content
        if !isBackground { showAgentPanel(false) }
    }

    func jumpContent(to time: Double) {
        contentSession.stop()
        seek(to: time)
        let x = CGFloat(time) * view.pps
        if x < view.scrollX + 12 || x > view.scrollX + view.viewWidth - 12 {
            setView(scrollX: x - view.viewWidth * 0.35)
        }
    }

    /// This command can only change manuscript spacing. Never call the
    /// subtitle splitter or derive a media edit from a caret position.
    func changeContentBreak(_ kind:ContentBreak.Kind,index:Int,offset:Int) {
        let session = contentSession, doc = session.document
        guard inspectorSection == .content, !agentPanelOpen, !session.shelfOpen,
              doc.assetID == documentSourceID, !cutInFlight, !cutRecoveryPending else { return }
        guard !edits.subtitleLocks.contains(book.current.slot) else {
            session.message = ui("文稿排版已锁定","Transcript formatting is locked.")
            return
        }
        var next = project
        guard doc.setBreak(kind,word:index,offset:offset,in:&next) else { return }
        session.choose(nil)
        mutate {
            $0.sourceBreaks = next.sourceBreaks
            $0.timelineBreaks = next.timelineBreaks
        }
    }

    func formatContent(_ style: String) {
        let session = contentSession
        guard let s = session.selection else { session.message = ui("请先选择原话","Select a quote first."); return }
        do {
            let doc = contentDocument(s.assetID)
            let range = try s.checked(in: doc)
            var p = project
            try doc.format(range, style, in: &p)
            mutate { $0.contentStyles = p.contentStyles }
            session.message = ""
        } catch let e as MCPToolError { session.message = e.message }
        catch { session.message = error.localizedDescription }
    }

    func checkContentMedia(_ edit: ContentEdit, in p: Project) throws {
        for id in Set(edit.clips.compactMap(\.assetID)) {
            if let asset = p.asset(id), !transcriptReuse.canRead(asset,in:p) {
                throw MCPToolError(ui("尚未确认素材与文稿一致，请稍后重试或重新链接。","Media not verified against this transcript. Retry or relink."))
            }
            guard let asset = p.asset(id), !media.isOffline(asset),
                  let stamp = media.playbackStamps[id], stamp == MediaStore.FileStamp(asset.url.path) else {
                throw MCPToolError(ui("选段包含离线素材，请先重新链接。","Relink offline media before inserting this selection."))
            }
        }
    }

    func confirmContentRipple(_ edit: ContentEdit) -> Bool {
        guard edit.ripple else { return true }
        let prompt = NSAlert()
        prompt.messageText = ui("在这里插入选段？","Insert the selection here?")
        prompt.informativeText = String(format: ui("从 %.2f 秒处分割并顺移后续所有轨道 %.2f 秒。不会覆盖已有片段。","Split at %.2f s and shift all following tracks by %.2f s. Existing clips will be kept."), edit.start, edit.duration)
        prompt.addButton(withTitle: ui("插入并顺移","Insert and Ripple"))
        prompt.addButton(withTitle: ui("取消","Cancel"))
        return prompt.runModal() == .alertFirstButtonReturn
    }

    @discardableResult
    func insertContent(_ s: ContentSelection, at t: Double, video: UUID? = nil, audio: UUID? = nil) -> Bool {
        insertContent([contentItem(s)], at:t, video:video, audio:audio)
    }

    @discardableResult
    func insertContent(_ items: [ContentShelfItem], at t: Double, video: UUID? = nil, audio: UUID? = nil) -> Bool {
        let session = contentSession
        session.stop()
        do {
            let base = project
            let stamp = cutStamp
            let edit = try ContentEdit(base, parts:contentParts(items), at:t, video:video, audio:audio)
            try checkContentMedia(edit, in: base)
            guard confirmContentRipple(edit) else { return false }
            try checkContentMedia(edit, in:project)
            guard project == base, stamp == cutStamp, !cutInFlight, !cutRecoveryPending else { throw MCPToolError(ui("剪辑线已变化，请重新拖放。","The timeline changed. Drag the selection again.")) }
            mutate { applyContent(edit,to:&$0) }
            guard let first = edit.clips.first, project.clip(first.id) != nil else {
                session.message = ui("未插入。请检查素材和字幕轨道是否已锁定。","Nothing inserted. Check media and caption locks.")
                return false
            }
            jumpContent(to: edit.start)
            session.shelfOpen = false
            session.message = items.count > 1
                ? String(format:ui("已插入 %d 段，共 %.1f 秒","Inserted %d passages · %.1f s"), items.count, edit.duration)
                : String(format: ui("已插入 %.1f 秒","Inserted %.1f s"), edit.duration)
            return true
        } catch let e as MCPToolError { session.message = e.message }
        catch { session.message = error.localizedDescription }
        return false
    }
}
