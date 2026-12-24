import SwiftUI

extension Project {
    /// Materialize the new speech independently of the active project, and transfer
    /// only unambiguous edits. Keep both sides of a conflict until it is resolved.
    mutating func prepareSheets(_ ids:Set<UUID>, reference: CaptionReference, old:Project) {
        guard let track = captions else { return }
        let canvas = CGSize(width:width,height:height)
        let previous = Dictionary(old.clips.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
        for i in clips.indices where ids.contains(clips[i].id) && clips[i].captioned == true {
            guard let take = clips[i].captionTake else { continue }
            let cues = SpeechSegmentation.make(take.words,reference:reference,style:track.style,size:canvas)
            let before = previous[clips[i].id]
            let existing = before?.captionSheet ?? []
            let reconciled = SpeechCue.reconcile(cues,prior:existing,raw:before?.captionTake?.words ?? [])
            clips[i].captionSheet = reconciled
        }
        captions?.retired = nil
    }
}

@MainActor
extension EditorModel {
    var currentCaptionTrack:CaptionTrack? {
        let tracks = project.captionTracks
        return tracks.first { $0.id == selectedCaptionTrack } ?? tracks.first
    }
    var captionReadOnly:Bool {
        currentCaptionTrack?.locked == true || edits.subtitleLocks.contains(book.current.slot)
    }
    var allCaptionBlocks:[CaptionBlock] { project.captionTracks.flatMap { blocks(on:$0.id) } }
    func selectCaptionTrack(_ id:UUID) {
        guard project.captionTrack(id) != nil, selectedCaptionTrack != id else { return }
        commitLive()
        selectedCaptionTrack = id
        captionSelection = []
        captionEditRequest = nil
    }
    /// Explicitly keep only the detached cues as standalone text. Others retain
    /// their source references and can still be refreshed by the translator.
    func keepUnlinkedCaptions(_ id:UUID) {
        guard project.captionTrack(id)?.role == .translation, project.captionTrack(id)?.locked == false,
              !edits.subtitleLocks.contains(book.current.slot) else { return }
        let rows = blocks(on:id).filter { $0.review == "orphan" }
        guard !rows.isEmpty else { return }
        mutate { project in
            for row in rows {
                project.changeCue(row) {
                    $0.references = nil
                    $0.originalText = nil
                    $0.edited = true
                    $0.review = nil
                }
            }
        }
    }
    func confirmDiscardTrack() {
        guard let track = currentCaptionTrack, !captionReadOnly else { return }
        let prompt = EditroomAlert()
        prompt.messageText = ui("删除「\(track.name)」？","Delete “\(track.name)”?")
        prompt.informativeText = ui("移除这条轨的 \(captionBlocks.count) 条画面字幕。保留文稿和其他字幕轨，可以撤销。",
                                     "Removes \(captionBlocks.count) captions. The transcript and other tracks stay intact. You can undo this.")
        prompt.addButton(withTitle:ui("删除","Delete")).hasDestructiveAction = true
        prompt.addButton(withTitle:ui("取消","Cancel"))
        if prompt.runModal() == .alertFirstButtonReturn { removeCaptionTrack() }
    }
    func toggleCaptionLock(_ id:UUID) {
        mutate { p in p.editTrack(id) { $0.frozen = $0.locked ? nil : true } }
    }
    func toggleTrackVisibility(_ id:UUID) {
        guard project.captionTrack(id)?.locked == false else { return }
        mutate { p in p.editTrack(id) { $0.hidden.toggle() } }
    }
    func moveCaptionTrack(_ id:UUID,by amount:Int) {
        var list = project.captionTracks.map(\.id)
        guard let i = list.firstIndex(of:id), list.indices.contains(i+amount),
              project.captionTrack(id)?.locked == false, project.captionTrack(list[i+amount])?.locked == false else { return }
        list.swapAt(i,i+amount)
        mutate { $0.captionOrder = list }
    }
    func duplicateCaptionTrack() {
        guard let track = currentCaptionTrack, !captionBlocks.isEmpty else { return }
        let rows = captionBlocks
        var copy = CaptionTrack()
        copy.purpose = .independent
        copy.title = ui("文字轨 ","Text ") + String(project.captionTracks.count+1)
        copy.style = track.style
        copy.language = track.language
        mutate { p in
            if track.role == .original { p.materialize(rows) }
            for i in p.clips.indices {
                guard var sheet = p.sheet(i,track:track.id) else { continue }
                for j in sheet.indices {
                    sheet[j].references = nil; sheet[j].originalText = nil; sheet[j].splitFrom = nil
                    sheet[j].id = UUID().uuidString
                }
                p.setSheet(sheet,index:i,track:copy.id)
            }
            p.captionAlternates = (p.captionAlternates ?? []) + [copy]
        }
        selectCaptionTrack(copy.id)
    }
    func captionWriteAllowed(_ next:Project) -> Bool {
        let before = project
        let allLocked = edits.subtitleLocks.contains(book.current.slot)
        if (allLocked && (before.captions != next.captions || before.captionAlternates != next.captionAlternates ||
            before.captionOrder != next.captionOrder || before.captionFixes != next.captionFixes ||
            before.captionSplits != next.captionSplits || before.captionedClips != next.captionedClips ||
            before.contentStyles != next.contentStyles || before.timelineBreaks != next.timelineBreaks ||
            before.sourceBreaks != next.sourceBreaks)) || !next.preservesCaptionLocks(comparedTo:before,permitUnlock:true) {
            captionRecognitionMessage = ui("相关字幕已锁定，未作修改。","No changes. Associated captions are locked.")
            return false
        }
        return true
    }

    @discardableResult func splitCaption(_ b:CaptionBlock,value:String,caret:Int) -> String? {
        guard !captionReadOnly, b.trackID == currentCaptionTrack?.id else { return nil }
        let rows = captionBlocks
        var p = project
        p.materialize(rows,limit:b.clipID)
        do {
            if value != b.text {
                p.setCaptionText(b,to:value)
                mirrorOriginalEdits([b],in:&p)
            }
            let id = try p.splitCue(b,value:value,caret:caret)
            mutate { $0 = p }
            guard captionBlocks.contains(where:{$0.id == id}) else { return nil }
            return id
        } catch {
            captionRecognitionMessage = InterviewSession.message(error)
            return nil
        }
    }
    func insertBlankCaption(beside b:CaptionBlock,before:Bool,value:String,source:UUID? = nil) -> String? {
        let text = value.trimmingCharacters(in:.whitespacesAndNewlines)
        let rows = inspectorRows(source)
        let target:Project
        if let source, let a = project.asset(source) { target = sourceSheet(a).0.projection(a) }
        else { target = project }
        guard !text.isEmpty, source != nil || !captionReadOnly, let id = b.trackID, let j = rows.firstIndex(where:{$0.id == b.id}),
              let i = target.index(of:b.clipID), !target.isLocked(target.clips[i].trackID) else { return nil }
        let c = target.clips[i]
        let from = before ? max(j > 0 ? rows[j-1].end : 0,c.start,b.start-2) : b.end
        let end = before ? b.start : min(c.end,j+1 < rows.count ? rows[j+1].start : c.end,b.end+2)
        guard end-from >= 1/target.fps-1e-7 else {
            captionRecognitionMessage = ui("相邻处没有可用间隙，原字幕已保留。","No free interval beside this caption.")
            return nil
        }
        var new = SpeechCue(words:[.init(start:c.sourceTime(at:from),end:c.sourceTime(at:end),text:text,uncertainSource:true)])
        new.edited = true; new.manualBreak = true; new.estimated = true; new.hold = c.sourceTime(at:end)
        func write(_ p:inout Project) {
            p.materialize(rows,limit:b.clipID)
            var sheet = p.sheet(i,track:id) ?? []
            sheet.append(new)
            p.setSheet(sheet.sorted{$0.from<$1.from},index:i,track:id)
        }
        if let source {
            guard updateSourceCaptions(source,rows:[b],write) else { return nil }
        } else { mutate(write) }
        return "\(id.uuidString)/\(b.clipID.uuidString)/\(new.id)"
    }
}
