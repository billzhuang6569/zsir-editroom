import SwiftUI
import Combine

/// The same scoped coverage cue is available to editors in both text panels.
struct CaptionCoverageStrip: View {
    @ObservedObject var model: EditorModel
    @ObservedObject private var job: CaptionTranslation
    @ObservedObject private var transcripts = Transcripts.shared
    let source: UUID?
    var showsObject: Bool
    var showsReview: Bool
    var showsStatus: Bool
    var content: ContentDocument? = nil
    @State private var coverage: CaptionCoverage?
    @State private var evidence = 0
    @State private var waveformStamp: Int?
    @State private var contentVersion: String?
    @State private var open = false
    @State private var started = false

    init(model:EditorModel,source:UUID?,showsObject:Bool = false,showsReview:Bool = false,
         showsStatus:Bool = false,content:ContentDocument? = nil) {
        self.model = model
        self.source = source
        self.showsObject = showsObject
        self.showsReview = showsReview
        self.showsStatus = showsStatus
        self.content = content
        job = model.translation
    }

    private struct Refresh: Equatable {
        var stamp: CutStamp
        var source: UUID?
        var evidence: Int
    }

    var body: some View {
        VStack(alignment:.leading,spacing:2) {
            if let coverage {
                let pending = model.project.recognitionReviews?.contains { $0.gapRepair == true && $0.source == source } == true
                HStack(spacing:6) {
                    if showsObject {
                        Text(coverage.objectName).lineLimit(1).truncationMode(.middle)
                    }
                    if showsObject { Text("·").accessibilityHidden(true) }
                    Text(contentVersion ?? coverage.versionLabel)
                        .lineLimit(1).fixedSize(horizontal:true,vertical:false).monospacedDigit()
                    Spacer(minLength:2)
                    if showsReview,pending { CaptionReviewAccess(model:model,source:source) }
                    if !coverage.gaps.isEmpty,!pending {
                        Button { open.toggle() } label: {
                            Label(ui("\(coverage.gaps.count) 处疑似漏字","\(coverage.gaps.count) suspected gaps"),
                                  systemImage:"exclamationmark.triangle")
                                .lineLimit(1).frame(minHeight:28)
                        }
                        .buttonStyle(.plain).foregroundStyle(Theme.review)
                        .accessibilityIdentifier("captions.coverage")
                        .popover(isPresented:$open,arrowEdge:.bottom) { gaps(coverage) }
                    }
                }
                .font(.system(size:WorkspaceTokens.TypeSize.micro,weight:.medium))
                .foregroundStyle(Theme.textDim)
            }
            if showsStatus,started { CaptionStatusView(model:model,job:job) }
        }
        .task(id:Refresh(stamp:model.cutStamp,source:source,evidence:evidence)) {
            guard !Task.isCancelled else { return }
            let result = model.captionCoverage(source:source)
            if !Task.isCancelled {
                coverage = result
                contentVersion = content?.coverageVersion
                waveformStamp = model.coverageWaveformStamp(source:source)
            }
        }
        .onReceive(model.media.inlineVisualUpdates.debounce(for:.milliseconds(200),scheduler:RunLoop.main)) { _ in
            let stamp = model.coverageWaveformStamp(source:source)
            if stamp != waveformStamp { waveformStamp = stamp; evidence &+= 1 }
        }
        .onReceive(transcripts.$states.dropFirst().debounce(for:.milliseconds(200),scheduler:RunLoop.main)) { _ in
            evidence &+= 1
        }
        .onChange(of:source) { _,_ in coverage = nil; open = false; started = false }
    }

    private func gaps(_ result: CaptionCoverage) -> some View {
        ScrollView {
            VStack(alignment:.leading,spacing:10) {
                ForEach(result.gaps) { gap in
                    HStack(spacing:8) {
                        VStack(alignment:.leading,spacing:4) {
                            Text("\(time(gap.range.lowerBound))–\(time(gap.range.upperBound))").monospacedDigit()
                            Text(gap.evidence.label).foregroundStyle(Theme.textDim)
                        }
                        Spacer(minLength:6)
                        Button(ui("局部识别","Transcribe range")) {
                            open = false
                            started = model.recognizeCaptionGap(gap,source:source)
                        }
                        .disabled(!Transcripts.available || model.captionRecognitionActive || job.active ||
                                  (source == nil && model.project.captions?.locked == true))
                        .accessibilityIdentifier("captions.repairGap")
                    }
                }
            }
            .font(.system(size:WorkspaceTokens.TypeSize.support))
            .padding(12)
        }
        .frame(width:290)
        .frame(maxHeight:230)
        .scrollBounceBehavior(.basedOnSize)
    }

    private func time(_ t:Double) -> String {
        let precision = 10.0
        let ticks = Int((t*precision).rounded())
        return String(format:"%02d:%02d.%d",ticks / 600,ticks / 10 % 60,ticks % 10)
    }
}
