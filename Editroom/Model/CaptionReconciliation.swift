import Foundation

/// A three-way merge lives on the original occurrence. Proposals have no nested
/// proposals, even after several retries. They do not render, translate or export.
struct CaptionProposal: Codable, Hashable {
    var keys:[String]
    var suggested:[SpeechCue]
}

extension SpeechCue {
    var protectedChange:Bool { edited == true || manualBreak == true || hidden == true || proposal != nil }

    /// Align runs at common source-clock boundaries. A new long sentence may
    /// cover several corrected short ones, or the reverse. Never match by text
    /// alone: an interview can contain the same sentence many times.
    static func reconcile(_ next:[SpeechCue], prior:[SpeechCue], raw:[Transcript.Word]) -> [SpeechCue] {
        guard !prior.isEmpty else { return next }
        var k = 0
        var result = [SpeechCue]()
        func merge(_ a:Range<Int>,_ b:Range<Int>) {
            var old = Array(prior[a])
            var fresh = Array(next[b])
            guard let first = old.first, let last = old.last else { result += fresh; return }
            let pending = old.contains { $0.proposal != nil }
            let changed = old.contains { $0.protectedChange }
            for index in old.indices { old[index].proposal = nil }
            if fresh.count == old.count {
                for pos in fresh.indices where abs(fresh[pos].from-old[pos].from)<0.22 &&
                    abs(fresh[pos].until-old[pos].until)<0.37 {
                    fresh[pos].id = old[pos].id
                }
            }
            guard changed else { result += fresh; return }
            while k < raw.count && raw[k].end <= first.from+0.00001 { k += 1 }
            let machine = raw[k...].prefix { $0.start < last.until-0.00001 }
            let source = CaptionLanguage.meaning(machine.map(\.text).joined())
            let revised = CaptionLanguage.meaning(fresh.map(\.canonical).joined())
            let mine = CaptionLanguage.meaning(old.map(\.canonical).joined())
            let aligned = fresh.first.map { abs($0.from-first.from) < 0.22 } == true &&
                fresh.last.map { abs($0.until-last.until) < 0.37 } == true
            // Keep manual word ownership, cadence, hidden rows and punctuation.
            // Only the backing machine take changes for an aligned correction.
            if !aligned || (revised != mine && (pending || source.isEmpty || revised != source)) {
                old[0].proposal = CaptionProposal(keys:old.map(\.id),suggested:fresh)
            }
            result += old
        }
        alignRuns(prior,next,merge)
        return result
    }

    /// Reuse the same clock-based alignment for pending reviews and legacy reconciliation.
    static func alignRuns(_ prior:[SpeechCue],_ next:[SpeechCue],_ merge:(Range<Int>,Range<Int>)->Void) {
        var i = 0, j = 0
        while i < prior.count && j < next.count {
            let a = i, b = j
            if prior[i].until <= next[j].from { i += 1 }
            else if next[j].until <= prior[i].from { j += 1 }
            else {
                i += 1; j += 1
                // Stop at a shared edge rather than merging a whole take for a
                // small ASR timing jitter. Retained and suggested runs cannot
                // overlap the adjacent protected run.
                while true {
                    let left = prior[i-1].until, right = next[j-1].until
                    if i < prior.count, right > prior[i].from+0.08, right > left+0.08 { i += 1 }
                    else if j < next.count, left > next[j].from+0.08, left > right+0.08 { j += 1 }
                    else { break }
                }
            }
            merge(a..<i,b..<j)
        }
        while i < prior.count { merge(i..<i+1,j..<j); i += 1 }
        while j < next.count { merge(i..<i,j..<j+1); j += 1 }
    }
}

struct CaptionDifference: Identifiable, Equatable {
    let clipID:UUID
    let key:String
    let time:Double
    let original:[SpeechCue]
    let suggestion:CaptionProposal
    enum Origin { case recognition, term, number, meaning }
    var origin:Origin = .recognition
    var id:String { (origin == .recognition ? "" : "local/") + clipID.uuidString + "/" + key }
}

extension Project {
    /// Bridge 46A's word fixes and explicit cut points on the private staging
    /// copy. The original, including a cache-backed take, remains restorable.
    mutating func liftCaptionCorrections(_ revision:CaptionRevision) {
        guard captions != nil else { return }
        var ids:Set<UUID> = []
        let boundaries = Dictionary(grouping:revision.splits ?? [],by:\.clipID)
        for i in clips.indices where clips[i].captionSheet == nil {
            let id = clips[i].id
            guard let take = revision.clips[id],
                  revision.fixes?[take.id]?.isEmpty == false || boundaries[id] != nil else { continue }
            ids.insert(id)
            clips[i].captionTake = take
        }
        guard !ids.isEmpty else { return }
        let rows = CaptionLayout.blocks(self){ _ in nil }.filter { ids.contains($0.clipID) }
        materialize(rows)
        for id in ids {
            guard let i = index(of:id), let take = clips[i].captionTake else { continue }
            let fixes = revision.fixes?[take.id] ?? []
            var sheet = clips[i].captionSheet ?? []
            for j in sheet.indices {
                let a = sheet[j].from - 0.0005, b = sheet[j].until + 0.0005
                if fixes.contains(where:{ $0.start >= a && $0.start < b }) { sheet[j].edited = true }
                if boundaries[id]?.contains(where:{ $0.afterSource >= a && $0.afterSource < b }) == true {
                    sheet[j].manualBreak = true
                }
            }
            for fix in fixes where fix.text.isEmpty && fix.merged != true {
                guard let w = take.words.first(where:{ abs($0.start-fix.start)<0.0005 }),
                      !sheet.contains(where:{ $0.from <= w.start && w.start < $0.until }) else { continue }
                sheet.append(SpeechCue(words:[w],hidden:true,edited:true))
            }
            clips[i].captionSheet = sheet.sorted { $0.from < $1.from }
        }
    }

    var captionDifferences:[CaptionDifference] {
        var list:[CaptionDifference] = []
        for c in captionedClips {
            guard let sheet = c.captionSheet else { continue }
            for (j,cue) in sheet.enumerated() {
                guard let proposal = cue.proposal, !proposal.keys.isEmpty else { continue }
                let run = Array(sheet[j...].prefix(proposal.keys.count))
                let end = c.sourceStart+c.sourceLength
                guard run.map(\.id) == proposal.keys,
                      let first = run.lazy.flatMap(\.words).first(where:{ c.includesCaptionWord($0,sourceEnd:end,fps:fps) })
                else { continue }
                let time = c.start+c.timelineSpan(from:c.sourceStart,to:max(c.sourceStart,first.start))
                list.append(.init(clipID:c.id,key:cue.id,time:time,original:run,suggestion:proposal))
            }
        }
        return list.sorted { $0.time < $1.time }
    }
    @discardableResult mutating func resolveDifference(_ item:CaptionDifference,accept:Bool) -> Bool {
        guard let main = captions, !main.locked, let i = index(of:item.clipID), !isLocked(clips[i].trackID),
              var sheet = clips[i].captionSheet, let j = sheet.firstIndex(where:{$0.id == item.key}),
              sheet[j].proposal == item.suggestion, !item.original.isEmpty,
              Array(sheet[j...].prefix(item.original.count)) == item.original else { return false }
        if accept { sheet.replaceSubrange(j..<j+item.original.count,with:item.suggestion.suggested) }
        else { sheet[j].proposal = nil }
        clips[i].captionSheet = sheet
        return true
    }
}

@MainActor
extension EditorModel {
    func resolveCaptionDifference(_ item:CaptionDifference,accept:Bool) {
        guard !captionReadOnly, !captionRecognitionActive, !translation.active else { return }
        if item.origin != .recognition { decideReference(item,accept:accept);return }
        mutate { _ = $0.resolveDifference(item,accept:accept) }
        inspectedCaptionDifference = nil
    }
}
