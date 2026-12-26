import Foundation

extension RecognitionScope {
    var label:String {
        switch self {
        case .gap: return ui("疑似漏字幕区间","Suspected caption gap")
        case .source: return ui("整份素材","Entire source")
        case .timeline: return ui("整条时间线 · 当前能听到的声音","Whole timeline · Audible mix")
        case .clips(let ids): return ui("所选 \(ids.count) 个片段的声音","Audio from \(ids.count) selected clips")
        case .cues(let ids): return ui("所选 \(ids.count) 条字幕范围内的混音","Mix under \(ids.count) selected captions")
        }
    }
}

extension SourceCaptionDifference {
    var reviewToken:String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let version = (try? encoder.encode(incoming)).map(CutHash.bytes) ?? after
        return CutHash.text([asset.uuidString,clip.uuidString,id,before,version].joined(separator:"\u{0}"))
    }
}

enum CaptionChangeReview:Identifiable {
    case original(SourceCaptionDifference)
    case job(RecognitionChange)
    var id:String {
        switch self {
        case .original(let d): return "source/"+d.reviewToken
        case .job(let d): return d.batch.uuidString+"/"+d.id
        }
    }
    var batch:String {
        switch self { case .original(let d): return d.asset.uuidString; case .job(let d): return d.batch.uuidString }
    }
    var source:UUID? { if case .job(let d) = self { return d.source }; return nil }
    var before:String { switch self { case .original(let d): return d.before; case .job(let d): return d.before } }
    var after:String { switch self { case .original(let d): return d.after; case .job(let d): return d.after } }
    var time:Double { switch self { case .original(let d): return d.rows[0].start; case .job(let d): return d.time } }
    var locked:Bool { switch self { case .original(let d): return d.locked; case .job(let d): return d.locked } }
    var conflict:Bool { switch self { case .original(let d): return d.conflict; case .job(let d): return d.conflict } }
    var tip:String {
        [ui("字幕有改动，是否更新？","Update this caption?"),before,"→ "+(after.isEmpty ? ui("隐藏","Hide") : after)].joined(separator:"\n")
    }
}

@MainActor extension EditorModel {
    func presentRecognition(_ scope:RecognitionScope) {
        guard !captionRecognitionActive,!translation.active else { return }
        recognitionScope = scope
        if case .source = scope {} else { showTimelineCaptions() }
        if !TestRuntime.background { PanelLayout.shared.inspectorCollapsed = false }
        showRecognitionSetup = true
    }

    func captionReview(_ row:CaptionBlock,source:UUID? = nil) -> CaptionChangeReview? {
        if project.recognitionReviews != nil,let match = recognitionChange(for:row,source:source) { return .job(match) }
        if source == nil,project.sourceCaptions != nil, row.trackID == project.captions?.id {
            for part in row.parts {
                if let d = sourceDifference(part.id),project.ignoredSourceReviews?[d.id] == nil || project.ignoredSourceReviews?[d.id] != d.reviewToken { return .original(d) }
            }
        }
        return nil
    }

    private var dismissedChanges:Set<String> {
        guard let seen = project.ignoredSourceReviews else { return [] }
        return Set(sourceDifferences.compactMap { seen[$0.id] == $0.reviewToken ? $0.id : nil })
    }

    func captionReviews(source:UUID? = nil) -> [CaptionChangeReview] {
        var list = recognitionChanges(source:source).map(CaptionChangeReview.job)
        if source == nil,project.sourceCaptions != nil {
            let ignored = dismissedChanges
            list += sourceDifferences.filter { !ignored.contains($0.id) }.map(CaptionChangeReview.original)
        }
        return list.sorted { $0.time < $1.time }
    }

    /// UI and external tools validate the same current candidate before making a single undo step.
    func preparedReview(_ item:CaptionChangeReview,accept:Bool,all:Bool) throws -> (Project,Int) {
        guard !cutRecoveryPending,!cutInFlight,!captionRecognitionActive,!translation.active,
              let current = captionReviews(source:item.source).first(where:{ $0.id == item.id }),
              current.before == item.before,current.after == item.after else { throw MCPToolError("stale_caption_change") }
        switch current {
        case .job(let change): return try resolvingRecognition(change,accept:accept,all:all)
        case .original(let change):
            var p = project
            let ids = dismissedChanges
            if accept {
                let count = prepareSourceUpdates(all ? nil : change,in:&p,asset:change.asset,ignored:ids)
                return (p,count)
            }
            var seen = p.ignoredSourceReviews ?? [:]
            var count = 0
            for d in sourceDifferences where d.asset == change.asset && (all || d.id == change.id) && !ids.contains(d.id) {
                seen[d.id] = d.reviewToken
                count += 1
            }
            p.ignoredSourceReviews = seen
            return (p,count)
        }
    }

    func finishReview(_ item:CaptionChangeReview,accept:Bool = true,all:Bool = false) {
        if case .job(let change) = item {
            _ = resolveRecognition(change,accept:accept,all:all)
            return
        }
        let batch = captionReviews(source:item.source).filter { $0.batch == item.batch }
        do {
            let (next,n) = try preparedReview(item,accept:accept,all:all)
            if next != project {
                try edits.checkLocks(project,next,slot:book.current.slot)
                mutate { $0 = next }
                refreshContent()
            }
            let skipped = (all ? batch.count : 1) - n
            if skipped > 0 {
                captionRecognitionMessage = ui("\(skipped) 处锁定或已变化，请单独核对。","Review \(skipped) locked or changed items individually.")
            }
        } catch { captionRecognitionMessage = ui("字幕已变化，请重新核对。","Captions changed. Please review again.") }
    }
}
