import Foundation
import AVFoundation

struct CaptionCoverage {
    struct Gap: Identifiable, Equatable {
        enum Evidence: String {
            case transcript, audio
            var label: String {
                switch self {
                case .transcript: return ui("另一份转写检测到讲话","Another transcript contains speech")
                case .audio: return ui("检测到可能是讲话的声音","Audio activity may be speech")
                }
            }
        }

        var range: Range<Double>
        var evidence: Evidence
        var id: Double { range.lowerBound }
    }

    var objectName: String
    var versionLabel: String
    var versionID: String = ""
    var gaps: [Gap] = []

    struct Audio {
        let clip: Clip
        let words: [Transcript.Word]
        let waveform: Waveform?
        let gainDB: Double
    }

    private static func span(_ a: Double, _ b: Double) -> Range<Double>? {
        a.isFinite && b.isFinite && b > a ? a..<b : nil
    }

    private static func union(_ spans: [Range<Double>], tolerance: Double = 0) -> [Range<Double>] {
        var output: [Range<Double>] = []
        for range in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = output.last, range.lowerBound <= last.upperBound + tolerance {
                output[output.count-1] = last.lowerBound..<max(last.upperBound,range.upperBound)
            } else { output.append(range) }
        }
        return output
    }

    private static func missing(_ span: Range<Double>, in blocked: [Range<Double>]) -> [Range<Double>] {
        var lo = 0, hi = blocked.count
        while lo < hi {
            let middle = (lo+hi)/2
            if blocked[middle].upperBound <= span.lowerBound { lo = middle+1 }
            else { hi = middle }
        }
        var cursor = span.lowerBound
        var results: [Range<Double>] = []
        for range in blocked[lo...] {
            guard range.lowerBound < span.upperBound else { break }
            if range.lowerBound > cursor { results.append(cursor..<range.lowerBound) }
            cursor = max(cursor,range.upperBound)
        }
        if cursor < span.upperBound { results.append(cursor..<span.upperBound) }
        return results
    }

    static func audibleClips(in project: Project) -> [Clip] {
        let tracks = Dictionary(uniqueKeysWithValues: project.audioTracks.filter(project.isAudible).map { ($0.id,$0.gainDB) })
        return project.clips.filter { clip in
            guard let gain = tracks[clip.trackID] else { return false }
            return clip.kind == .audio && clip.playsSource && !clip.isReversed &&
                gain + clip.gainDB >= -55 && clip.duration > 0 && clip.sourceLength > 0
        }
    }

    /// Suppressed lines also occupy their interval. A person hiding a line
    /// has already made a decision about that part of the timeline.
    static func spans(_ cues: [SpeechCue], in clip: Clip) -> [Range<Double>] {
        cues.compactMap { cue in
            let start = clip.start + clip.timelineSpan(from:clip.sourceStart,to:cue.from)
            let end = clip.start + clip.timelineSpan(from:clip.sourceStart,to:cue.until)
            return span(max(clip.start,start),min(clip.end,end))
        }
    }

    static func find(covered: [Range<Double>], audio: [Audio]) -> [Gap] {
        let blocked = union(covered)
        var transcriptEvidence: [Range<Double>] = []
        var acousticEvidence: [Range<Double>] = []
        for item in audio {
            let clip = item.clip
            guard let extent = span(clip.start,clip.end), item.gainDB + clip.gainDB >= -55 else { continue }
            let words = item.words.compactMap { word -> Range<Double>? in
                guard word.uncertainSource != true, Self.speechText(word.text) else { return nil }
                let start = clip.start + clip.timelineSpan(from:clip.sourceStart,to:word.start)
                let end = clip.start + clip.timelineSpan(from:clip.sourceStart,to:word.end)
                return span(max(extent.lowerBound,start),min(extent.upperBound,end))
            }
            for word in words {
                for open in missing(word,in:blocked) {
                    if item.waveform == nil || samples(item,open).contains(where: { $0 > 0.0025 }) {
                        transcriptEvidence.append(open)
                    }
                }
            }
            guard item.waveform != nil else { continue }
            for open in missing(extent,in:blocked) where open.upperBound-open.lowerBound >= 1.4 {
                acousticEvidence += voiced(item, in:open)
            }
        }
        let spoken = union(transcriptEvidence,tolerance:0.45).flatMap { missing($0,in:blocked) }.filter { $0.upperBound-$0.lowerBound >= 0.8 }
        let energetic = union(acousticEvidence).flatMap { missing($0,in:spoken) }.filter { $0.upperBound-$0.lowerBound >= 1.4 }
        return (spoken.map { Gap(range:$0,evidence:.transcript) } + energetic.map { Gap(range:$0,evidence:.audio) })
            .sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    static func speechText(_ text: String) -> Bool {
        let clean = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard let first = clean.first, !"[（(【♪♫".contains(first) else { return false }
        return clean.contains { $0.isLetter || $0.isNumber }
    }

    private static func samples(_ item: Audio, _ range: Range<Double>) -> [Float] {
        guard let waveform = item.waveform, waveform.peaksPerSecond.isFinite, waveform.peaksPerSecond > 0 else { return [] }
        let clip = item.clip, rate = waveform.peaksPerSecond, values = waveform.rms
        let offset = clip.sourceTime(at:range.lowerBound) * rate
        let end = clip.sourceTime(at:range.upperBound) * rate
        guard offset.isFinite, end.isFinite else { return [] }
        let first = Int(max(0,min(Double(values.count),offset.rounded(.down))))
        let stop = Int(max(0,min(Double(values.count),end.rounded(.up))))
        guard stop > first else { return [] }
        let gain = Float(pow(10,min(18,item.gainDB + clip.gainDB)/20))
        return values[first..<stop].enumerated().map { index,value in
            let at = clip.start + clip.timelineSpan(from:clip.sourceStart,to:Double(index+first)/rate)
            let fadeIn = clip.fadeIn > 0 ? (clip.fadeInCurve ?? .linear).apply((at-clip.start)/clip.fadeIn) : 1
            let fadeOut = clip.fadeOut > 0 ? (clip.fadeOutCurve ?? .linear).apply((clip.end-at)/clip.fadeOut) : 1
            return value.isFinite ? value * gain * Float(min(fadeIn,fadeOut)) : 0
        }
    }

    /// Dynamics alone are weaker than words. Require repeated voiced passages
    /// separated by quiet and exclude steady beds and isolated breaths/clicks.
    private static func voiced(_ item: Audio, in range: Range<Double>) -> [Range<Double>] {
        let samples = samples(item,range)
        guard let waveform = item.waveform, samples.count > 1 else { return [] }
        let rate = waveform.peaksPerSecond
        let clip = item.clip
        let start = max(0,floor(clip.sourceTime(at:range.lowerBound)*rate))/rate
        var runs: [Range<Double>] = []
        var active: Int?
        for i in 0...samples.count {
            if i < samples.count, samples[i] > 0.009 {
                if active == nil { active = i }
            } else if let first = active {
                if Double(i-first)/rate >= 0.12 && Double(i-first)/rate <= 1.6 {
                    let a = clip.start + clip.timelineSpan(from:clip.sourceStart,to:start + Double(first)/rate)
                    let b = clip.start + clip.timelineSpan(from:clip.sourceStart,to:start + Double(i)/rate)
                    if let run = span(max(range.lowerBound,a),min(range.upperBound,b)) { runs.append(run) }
                }
                active = nil
            }
        }
        var output: [Range<Double>] = []
        var group: [Range<Double>] = []
        func appendGroup() {
            guard group.count >= 4,let first = group.first,let last = group.last,
                  last.upperBound-first.lowerBound >= 1.4 else { return }
            output.append(first.lowerBound..<last.upperBound)
        }
        for run in runs {
            if let last = group.last, run.lowerBound-last.upperBound > 0.6 {
                appendGroup()
                group.removeAll(keepingCapacity:true)
            }
            group.append(run)
        }
        appendGroup()
        return output
    }
}

@MainActor
extension EditorModel {
    func captionCoverage(source: UUID?) -> CaptionCoverage {
        let project = project
        let asset = project.asset(source)
        let title = asset.map { ui("素材 · \($0.name)","Source · \($0.name)") } ??
            ui("时间线 · \(timelineTitle)","Timeline · \(timelineTitle)")
        let sourceTranscript = asset.map { sourceSheet($0) }
        let sheet = sourceTranscript?.0
        let visibleRows = source == nil ? project.captions.map { blocks(on:$0.id) } ?? [] : sourceTranscript?.1 ?? []
        let version: String
        if visibleRows.isEmpty { version = ui("暂无转写","No transcript") }
        else if sheet?.partial == true { version = ui("部分转写","Partial transcript") }
        else if sheet?.changes?.isEmpty == false || sheet?.cues.contains(where:{ $0.edited == true }) == true {
            version = ui("已校对","Edited")
        } else if source == nil { version = ui("成片字幕","Timeline captions") }
        else { version = ui("原始转写","Original transcript") }
        let digest = CutHash.text(visibleRows.map { "\($0.start)\t\($0.end)\t\($0.text)" }.joined(separator:"\n"))
        var result = CaptionCoverage(objectName:title,versionLabel:version,versionID:digest)
        let rows = visibleRows.compactMap { row in
            row.start.isFinite && row.end.isFinite && row.start < row.end ? row.start..<row.end : nil
        }
        if let asset,let sheet {
            guard asset.kind == .audio || asset.hasAudio, asset.duration > 0, !media.looksOffline(asset) else { return result }
            let clip = sheet.projection(asset).clips[0]
            let waveform = media.waveform(asset.id,audioStreamID:asset.audioStreamID)
            let input = CaptionCoverage.Audio(clip:clip,words:sheet.original ?? [],waveform:waveform,gainDB:0)
            result.gaps = CaptionCoverage.find(covered:rows+CaptionCoverage.spans(sheet.cues,in:clip),audio:[input])
            return result
        }
        guard source == nil, project.captions?.retired != true else { return result }
        let clips = CaptionCoverage.audibleClips(in:project)
        var covered = rows
        var audio: [CaptionCoverage.Audio] = []
        var transcripts: [CoverageAudioKey: [Transcript.Word]] = [:]
        for clip in clips {
            guard let asset = project.asset(clip.assetID), !media.looksOffline(asset) else { continue }
            covered += CaptionCoverage.spans(clip.captionSheet ?? [],in:clip)
            let waveform = media.waveform(asset.id,audioStreamID:clip.audioStreamID)
            let key = CoverageAudioKey(asset:asset.id,stream:clip.audioStreamID)
            if transcripts[key] == nil { transcripts[key] = coverageWords(asset,stream:clip.audioStreamID) }
            let words = transcripts[key] ?? []
            let visible = wordsInOccurrence(words,clip:clip)
            audio.append(.init(clip:clip,words:visible,waveform:waveform,gainDB:project.track(clip.trackID)?.gainDB ?? 0))
        }
        result.gaps = CaptionCoverage.find(covered:covered,audio:audio)
        return result
    }

    /// Lightweight signal for the waveform observer, which also receives unrelated
    /// filmstrip and viewer thumbnail updates.
    func coverageWaveformStamp(source:UUID?) -> Int {
        var hash = Hasher()
        if let asset = project.asset(source) {
            hash.combine(media.waveform(asset.id,audioStreamID:asset.audioStreamID)?.rms.count)
        } else if source == nil {
            for clip in CaptionCoverage.audibleClips(in:project) {
                guard let asset = clip.assetID else { continue }
                hash.combine(media.waveform(asset,audioStreamID:clip.audioStreamID)?.rms.count)
            }
        }
        return hash.finalize()
    }

    @discardableResult
    func recognizeCaptionGap(_ gap:CaptionCoverage.Gap,source:UUID?) -> Bool {
        guard !captionRecognitionActive,!translation.active,!cutInFlight,!cutRecoveryPending else { return false }
        guard captionCoverage(source:source).gaps.contains(gap) else {
            captionRecognitionMessage = ui("疑似漏字幕区间已变化，请重新查看。","This suspected gap changed. Check the current range.")
            return false
        }
        startRecognition(scope:.gap(source:source,range:gap.range),reference:CaptionReference())
        return true
    }

    private struct CoverageAudioKey: Hashable {
        let asset: UUID
        let stream: Int32?
    }

    private func wordsInOccurrence(_ words: [Transcript.Word], clip:Clip) -> [Transcript.Word] {
        var first = 0, stop = words.count
        while first < stop {
            let middle = (first+stop)/2
            if words[middle].start < clip.sourceStart { first = middle+1 }
            else { stop = middle }
        }
        let end = clip.sourceStart + clip.sourceLength
        return Array(words.dropFirst(max(0,first-1)).prefix { $0.start < end })
    }

    private func coverageWords(_ asset: MediaAsset, stream: Int32?) -> [Transcript.Word] {
        let selected = media.runtimes[asset.id]?.audioRuntime(stream)?.audioTrack?.trackID
        let source = media.runtimes[asset.id]?.audioRuntime(asset.audioStreamID)?.audioTrack?.trackID
        let raw = media.transcript(asset.id,audioStreamID:stream) ??
            Transcripts.shared.transcript(for:asset.url,audioStreamID:stream)
        let usesSource = stream == asset.audioStreamID || (selected != nil && selected == source)
        let inactive = (selected ?? stream).flatMap { project.inactiveSourceAudioEditions?[asset.id]?[$0]?.captions }
        let sheet = usesSource ? project.sourceCaptions?[asset.id] : inactive
        return ((sheet?.words ?? []) + (raw?.words ?? []))
            .filter { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start }
            .sorted { $0.start < $1.start }
    }
}

extension ContentDocument {
    var coverageVersion: String? {
        guard !words.isEmpty else { return nil }
        if partialSource { return ui("部分转写","Partial transcript") }
        return assetID == nil ? ui("成片文稿","Timeline transcript") : nil
    }
}
