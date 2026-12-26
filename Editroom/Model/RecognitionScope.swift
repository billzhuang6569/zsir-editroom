import Foundation

enum RecognitionScope:Equatable {
    case timeline, clips(Set<UUID>), cues(Set<String>), source(UUID)
    case gap(source:UUID?, range:Range<Double>)

    var sourceID: UUID? {
        switch self {
        case .source(let id), .gap(.some(let id),_): return id
        default: return nil
        }
    }
}

struct RecognitionResult {
    var batch:UUID
    var filled = 0
    var pending = 0
    var skipped = 0
    var ranges:[Range<Double>]
}

/// The rendered input and the writable occurrences are deliberately different.
/// A selection of clips isolates the chosen voices. A caption selection hears the
/// actual mix at those instants, but grants no write access to surrounding lines.
struct RecognitionPlan {
    var input:Project
    var targets:Set<UUID>
    var ranges:[Range<Double>]
    var source:UUID?
    var selected:[UUID:Set<String>] = [:]
    var skipped = 0
    var gapOnly = false

    static func make(_ scope:RecognitionScope, in project:Project, rows:[CaptionBlock] = []) throws -> Self {
        let changed = MCPToolError(ui("选择已变化，请重新选择。","The selection has changed. Select again."))
        let muted = MCPToolError(ui("没有可识别的声音，请检查静音、独听和锁定状态。","No available audio. Check mute, solo and locks."))
        if let id = scope.sourceID {
            guard let asset = project.asset(id),asset.duration.isFinite,asset.duration > 0,
                  asset.kind == .audio || asset.hasAudio else { throw muted }
            let p = SourceCaptions(cues:[],partial:false).projection(asset)
            if case .gap(_,let range) = scope {
                guard valid(range, duration:asset.duration) else { throw changed }
                return Self(input:p,targets:[id],ranges:[range],source:id,gapOnly:true)
            }
            return Self(input:p,targets:[id],ranges:[0..<asset.duration],source:id)
        }
        guard project.captions?.locked != true else {
            throw MCPToolError(ui("原声字幕已锁定。","Original captions are locked."))
        }
        let available = project.mixTargets
        var plan = Self(input:project,targets:available,ranges:[])
        switch scope {
        case .timeline:
            if project.duration > 0 { plan.ranges = [0..<project.duration] }
        case .clips(let ids):
            let clips = project.clips.filter { ids.contains($0.id) && ($0.kind == .audio || $0.kind == .video) }
            guard !ids.isEmpty, clips.count == ids.count else { throw changed }
            let video = Set(clips.filter { $0.kind == .video }.map(\.id))
            let requested = project.captionTargets(video).union(clips.filter { $0.kind == .audio }.map(\.id))
            plan.targets = available.intersection(requested)
            plan.skipped = requested.subtracting(available).count
            plan.input.clips.removeAll { $0.kind == .audio && !plan.targets.contains($0.id) }
            plan.ranges = plan.input.clips.filter { plan.targets.contains($0.id) }.map { $0.start..<$0.end }
        case .cues(let ids):
            let matches = rows.filter { ids.contains($0.id) && $0.trackID == project.captions?.id }
            guard !ids.isEmpty, matches.count == ids.count else { throw changed }
            for row in matches {
                for part in row.parts {
                    guard let key = part.cueKey, available.contains(part.clipID) else { throw muted }
                    plan.selected[part.clipID,default:[]].insert(key)
                }
                let end = min(project.duration,row.words.last?.spokenEnd ?? row.words.last?.end ?? row.end)
                guard end > row.start else { throw changed }
                plan.ranges.append(row.start..<end)
            }
            plan.targets = Set(plan.selected.keys)
        case .gap(nil,let range):
            guard valid(range,duration:project.duration),project.captions?.retired != true else { throw changed }
            plan.gapOnly = true
            plan.ranges = [range]
            plan.targets = available.intersection(CaptionCoverage.audibleClips(in:project)
                .filter { range.overlaps($0.start..<$0.end) }.map(\.id))
        case .source, .gap: throw changed
        }
        guard !plan.targets.isEmpty, !plan.ranges.isEmpty else { throw muted }
        var merged:[Range<Double>] = []
        for r in plan.ranges.sorted(by:{ $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, r.lowerBound <= last.upperBound {
                merged[merged.count-1] = last.lowerBound..<max(last.upperBound,r.upperBound)
            } else { merged.append(r) }
        }
        plan.ranges = merged
        return plan
    }

    private static func valid(_ range:Range<Double>,duration:Double) -> Bool {
        range.lowerBound.isFinite && range.upperBound.isFinite && range.lowerBound >= 0 &&
            range.upperBound <= duration && !range.isEmpty
    }

    /// Map each independent local recognition result back without including any
    /// segment padding or borrowing words across the unselected gaps.
    static func placed(_ words:[Transcript.Word], in range:Range<Double>) -> [Transcript.Word] {
        words.compactMap { raw in
            guard raw.start.isFinite,raw.end.isFinite,!raw.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return nil }
            var w = raw
            w.start = max(range.lowerBound,range.lowerBound+raw.start)
            w.end = min(range.upperBound,range.lowerBound+raw.end)
            return w.end > w.start ? w : nil
        }
    }

    /// Never run reconciliation on this scratch mix. The comparison must see
    /// the new recognition verbatim, including changes to hand-edited rows.
    func draft(_ words:[Transcript.Word],reference:CaptionReference) throws -> Project {
        var p = input
        if p.captions == nil { p.captions = CaptionTrack() }
        let speech = gapOnly ? words.filter { CaptionCoverage.speechText($0.text) } : words
        guard p.applyMix(speech,targets:targets) > 0 else {
            throw MCPToolError(ui("未识别到可用语音，保留原稿。","No speech found. Original retained."))
        }
        p.prepareSheets(targets,reference:reference,old:Project())
        return p
    }
}
