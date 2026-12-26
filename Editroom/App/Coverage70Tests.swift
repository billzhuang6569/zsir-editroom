import Foundation

extension SelfTest {
    @MainActor static func checkCoverage70() throws {
        func cue(_ start:Double,_ end:Double,_ text:String) -> SpeechCue {
            SpeechCue(words:[.init(start:start,end:end,text:text)])
        }
        func wave(_ levels:[Float]) -> Waveform {
            Waveform(peaksPerSecond:100,peaks:levels,left:levels,right:levels,rms:levels)
        }
        var project = Project()
        let asset = MediaAsset(path:"/offline/synthetic-voice.wav",name:"Synthetic voice",kind:.audio,
                               duration:16,width:0,height:0,fps:0,hasAudio:true)
        project.assets = [asset]
        project.captions = CaptionTrack()
        var left = cue(0.5,2,"edited before")
        left.edited = true
        let right = cue(10.8,12,"keep after")
        let clip = Clip(trackID:project.audioTracks[0].id,kind:.audio,assetID:asset.id,start:0,duration:16,
                        captioned:true,captionSheet:[left,right])
        project.clips = [clip]
        let omitted = 2.0..<10.8
        let speech = (0..<22).map { i -> Transcript.Word in
            let start = 2 + Double(i)*0.4
            let end = i == 21 ? 10.8 : start+0.31
            return .init(start:start,end:end,text:"word")
        }
        let levels = (0..<1600).map { i -> Float in
            (200..<1080).contains(i) && i%40 < 26 ? 0.025 : 0
        }
        let active = CaptionCoverage.Audio(clip:clip,words:speech,waveform:wave(levels),gainDB:0)
        let covered = CaptionCoverage.spans([left,right],in:clip)
        let gaps = CaptionCoverage.find(covered:covered,audio:[active])
        try verifyStudio(gaps == [.init(range:omitted,evidence:.transcript)],"Build 70 8.8-second spoken caption gap")
        let silent = CaptionCoverage.Audio(clip:clip,words:speech,waveform:wave(Array(repeating:0,count:1600)),gainDB:0)
        try verifyStudio(CaptionCoverage.find(covered:covered,audio:[silent]).isEmpty,"Build 70 silence vetoes stale transcript")
        let music = CaptionCoverage.Audio(clip:clip,words:[],waveform:wave(Array(repeating:0.02,count:1600)),gainDB:0)
        try verifyStudio(CaptionCoverage.find(covered:covered,audio:[music]).isEmpty,"Build 70 steady music bed does not resemble speech")
        let breath = CaptionCoverage.Audio(clip:clip,words:[],
                                          waveform:wave((0..<1600).map { (340..<410).contains($0) ? 0.02 : 0 }),gainDB:0)
        try verifyStudio(CaptionCoverage.find(covered:covered,audio:[breath]).isEmpty,"Build 70 isolated breath does not trigger coverage")
        var hidden = cue(2,10.8,"intentionally hidden")
        hidden.hidden = true
        try verifyStudio(CaptionCoverage.find(covered:covered + CaptionCoverage.spans([hidden],in:clip),audio:[active]).isEmpty,
                         "Build 70 deliberate hide remains suppressed")
        var muted = project
        muted.audioTracks[0].muted = true
        var solo = project
        solo.audioTracks[1].solo = true
        try verifyStudio(CaptionCoverage.audibleClips(in:muted).isEmpty && CaptionCoverage.audibleClips(in:solo).isEmpty,
                         "Build 70 mute and solo exclude the clip")

        let plan = try RecognitionPlan.make(.gap(source:nil,range:omitted),in:project)
        let candidate = try plan.draft([.init(start:2.1,end:3,text:"Candidate")],reference:CaptionReference())
        let (staged,report) = try plan.stage(candidate,in:project)
        try verifyStudio(plan.ranges == [omitted] && report.filled == 0 && report.pending == 1 && staged.clips == project.clips,
                         "Build 70 local recognition creates a pending insertion without editing captions")
        var accepted = staged
        let pending = accepted.pendingRecognition(source:nil)
        guard let item = pending.first else { throw MCPToolError("Missing gap repair review") }
        let applied = accepted.decideRecognition(item,accept:true,all:false)
        let corrected = accepted.clip(clip.id)?.captionSheet ?? []
        try verifyStudio(applied == 1 && item.before.isEmpty && !item.after.isEmpty &&
                         corrected.count == 3 && corrected.first == left && corrected.last == right,
                         "Build 70 acceptance inserts new speech and preserves adjacent captions")
        var ignored = staged
        try verifyStudio(ignored.decideRecognition(item,accept:false,all:false) == 1 && ignored.clips == project.clips,
                         "Build 70 rejecting a proposed repair leaves captions intact")

        var blank = project
        blank.captions = nil
        blank.clips[0].captioned = nil
        blank.clips[0].captionSheet = nil
        let blankPlan = try RecognitionPlan.make(.gap(source:nil,range:omitted),in:blank)
        let blankDraft = try blankPlan.draft([.init(start:2.1,end:3,text:"Candidate")],reference:CaptionReference())
        var blankReview = try blankPlan.stage(blankDraft,in:blank).0
        guard let insertion = blankReview.pendingRecognition(source:nil).first else { throw MCPToolError("Missing blank repair review") }
        try verifyStudio(blankReview.captions == nil && blankReview.clips == blank.clips &&
                         blankReview.decideRecognition(insertion,accept:true,all:false) == 1 && blankReview.captions != nil,
                         "Build 70 first caption also waits for review before creating a track")

        let sourcePlan = try RecognitionPlan.make(.gap(source:asset.id,range:omitted),in:project)
        let sourceDraft = try sourcePlan.draft([.init(start:2.1,end:3,text:"Candidate")],reference:CaptionReference())
        let baseline = SourceCaptions(cues:[left,right],partial:true)
        var sourceReview = try sourcePlan.stage(sourceDraft,in:project,baseline:baseline).0
        guard let insertion = sourceReview.pendingRecognition(source:asset.id,baseline:baseline).first else {
            throw MCPToolError("Missing source repair review")
        }
        try verifyStudio(sourceReview.sourceCaptions == nil &&
                         sourceReview.decideRecognition(insertion,accept:true,all:false,baseline:baseline) == 1 &&
                         sourceReview.clips == project.clips && sourceReview.sourceCaptions?[asset.id]?.cues.count == 3,
                         "Build 70 source repair stays on the source clock and keeps timeline instances")
    }
}
