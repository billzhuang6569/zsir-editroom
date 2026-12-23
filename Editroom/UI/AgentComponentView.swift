import AppKit
import SwiftUI
import Combine

/// Native parts of an assistant message. Their layout slots are in the same
/// Markdown flow as the surrounding paragraphs; a later turn cannot move them.
struct AgentComponentView:View {
    @ObservedObject var model:EditorModel
    let component:AgentReplyComponent
    @State private var accepted = false

    var body:some View {
        Group {
            switch component.body {
            case .caption(let source,let row,let after):
                let active = component.available(in:model)
                let current = source.map { model.inspectorRows($0) } ?? row.trackID.map { model.blocks(on:$0) } ?? []
                let applied = accepted && current.contains { $0.id == row.id && $0.text == after }
                VStack(alignment:.leading,spacing:8) {
                    HStack(spacing:6) {
                        Image(systemName:"captions.bubble")
                        Text(source.flatMap { model.project.asset($0)?.name } ?? model.timelineTitle)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength:2)
                        Button(InterviewEvidence.clock(row.start)) {
                            if let source { model.seekSourceCaption(source,at:row.start,until:row.end) }
                            else { model.jumpContent(to:row.start) }
                        }.buttonStyle(.plain).monospacedDigit().disabled(!active && !applied)
                    }.font(.system(size: WorkspaceTokens.TypeSize.support,weight:.medium)).foregroundStyle(Theme.textDim)
                    Text(row.text).strikethrough().foregroundStyle(Theme.textDim).textSelection(.enabled)
                    Text(after).foregroundStyle(Theme.text).textSelection(.enabled)
                    HStack {
                        Text(applied ? ui("已采用","Applied") : active ?
                             (source == nil ? ui("时间线原声校对","Edit original speech") : ui("素材校对","Edit source")) :
                             ui("字幕已变化或锁定","Changed or locked"))
                            .font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim)
                        Spacer(minLength:2)
                        if active {
                            Button(ui("采用修改","Apply edit")) { accepted = component.accept(on:model) }
                                .disabled(model.interview.busy || model.cutInFlight)
                        }
                    }
                }.font(.system(size: WorkspaceTokens.TypeSize.reading)).lineSpacing(3).padding(12)
            case .source,.timeline:
                if component.available(in:model) {
                    AgentRangeCard(model:model,component:component).id(component.id)
                } else {
                    Label(ui("原位置已变化，请重新选择。","The range is no longer available."),systemImage:"clock.arrow.circlepath")
                        .font(.system(size: WorkspaceTokens.TypeSize.control)).foregroundStyle(Theme.textDim).padding(12)
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
            .background(Theme.raised,in:RoundedRectangle(cornerRadius:WorkspaceTokens.Radius.card,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:WorkspaceTokens.Radius.card,style:.continuous).strokeBorder(Theme.stroke).allowsHitTesting(false))
    }
}

/// Only the viewport and source marks are local. Transcript data, pictures,
/// sound, track locks, the timeline clock and undo all belong to EditorModel.
@MainActor
final class AgentRangeState:ObservableObject {
    let component:AgentReplyComponent
    let source:UUID?
    let interval:Range<Double>
    let layers:[AgentReplyComponent.Layer]
    @Published var range:SourceRange
    @Published var note = ""
    weak var canvas:AgentRangeCanvas?

    init(_ component:AgentReplyComponent,on m:EditorModel) {
        self.component = component
        let grid:SourceGrid
        switch component.body {
        case .source(let ref,_,let span,let rows):
            source = ref.assetID;interval = span;layers = rows
            let a = m.project.asset(ref.assetID)
            grid = a.flatMap { m.browser.current($0,m.cutStamp,m.media)?.grid } ?? SourceGrid(duration:ref.duration,rate:a?.fps ?? 30)
        case .timeline(let span):
            source = nil;interval = span;layers = []
            grid = SourceGrid(duration:max(m.project.duration,0.001),rate:m.project.fps)
        case .caption: preconditionFailure("A caption correction has no timeline viewport")
        }
        var r = SourceRange(grid:grid)
        r.cursor = grid.index(interval.lowerBound)
        r.start = grid.index(interval.lowerBound)
        r.end = min(grid.count,grid.index(max(interval.lowerBound,interval.upperBound-0.00001))+1)
        Self.fit(&r,around:interval)
        range = r
    }

    private static func fit(_ r:inout SourceRange,around span:Range<Double>) {
        let width = span.upperBound-span.lowerBound
        let padding = min(5,max(0.5,width*0.16))
        let l = max(0,span.lowerBound-padding), h = min(r.grid.duration,span.upperBound+padding)
        r.zoom = min(262144,max(1,r.grid.duration/max(2*r.grid.unit.seconds,h-l)))
        r.offset = max(0,min(l,r.lastOffset))
    }
    func updateDuration(_ m:EditorModel) {
        guard source == nil, m.project.duration > 0 else { return }
        var r = range
        r.remap(to:SourceGrid(duration:m.project.duration,rate:m.project.fps))
        if r != range { range = r }
    }

    func focus() { if let canvas { canvas.window?.makeFirstResponder(canvas) } }

    func scrub(_ time:Double,on m:EditorModel) {
        guard component.available(in:m), time.isFinite else { return }
        if let source {
            let index = range.grid.index(time)
            range.cursor = index
            range.reveal()
            activateSource(m,source)
        } else {
            m.focusArea(.timeline)
            m.jumpContent(to:min(m.project.duration,max(0,time)))
        }
    }
    private func activateSource(_ m:EditorModel,_ source:UUID) {
        guard let asset = m.project.asset(source) else { return }
        m.stopInterviewPreview()
        m.contentSession.stop()
        if m.isPlaying { m.pause() }
        m.browser.stop()
        m.browser.open(asset,model:m)
        guard m.browser.target?.id == source else { return }
        m.editorArea = .media
        m.sourceReviewID = source
        m.activeAgentPreviewID = component.id
        var next = range
        if next.grid != m.browser.range.grid { next.remap(to:m.browser.range.grid);range = next }
        m.browser.range = next
        m.browser.show(m)
    }

    func reactToPlayback(_ m:EditorModel,range next:SourceRange) {
        guard let source, m.activeAgentPreviewID == component.id, m.sourceReviewID == source,
              m.browser.target?.id == source, next != range else { return }
        range = next
    }

    @discardableResult
    func perform(_ action:ShortcutAction,on m:EditorModel) -> Bool {
        guard component.available(in:m) else { return true }
        switch action {
        case .zoomIn,.zoomOut,.zoomToFit:
            var next = range
            if action == .zoomToFit { Self.fit(&next,around:interval) }
            else {
                let t = source == nil ? m.playhead : range.time
                let pointer = (t-next.offset)/next.span
                next.setZoom(action == .zoomIn ? 2 : 0.5,pointer:(0...1).contains(pointer) ? pointer : 0.5)
            }
            range = next
            if let source, m.activeAgentPreviewID == component.id && m.browser.target?.id == source {
                m.browser.range = next
            }
        case .setIn,.setOut,.clearInOut:
            if let source {
                if action == .clearInOut { range.start = nil; range.end = nil }
                else { range.mark(action == .setIn) }
                activateSource(m,source)
            } else {
                m.focusArea(.timeline)
                if action == .setIn { m.setInPoint() }
                else if action == .setOut { m.setOutPoint() }
                else { m.clearRange() }
            }
        case .stepForward,.stepBack:
            let direction = action == .stepForward ? 1 : -1
            if source != nil { scrub(range.grid.time(range.cursor+direction),on:m) }
            else { m.focusArea(.timeline);m.step(frames:direction) }
        case .goToStart,.goToEnd:
            scrub(action == .goToStart ? range.lower : max(range.lower,range.upper-range.grid.unit.seconds),on:m)
        case .playPause:
            if let source {
                if m.browser.playing && m.activeAgentPreviewID == component.id { m.browser.stop() }
                else {
                    if range.time < range.lower || range.time >= range.upper { range.cursor = range.grid.index(range.lower) }
                    activateSource(m,source)
                    if m.browser.target?.id == source { m.browser.toggle(m) }
                }
            } else {
                m.focusArea(.timeline)
                m.stopInterviewPreview()
                if !m.isPlaying && !interval.contains(m.playhead) { m.jumpContent(to:interval.lowerBound) }
                m.togglePlay()
            }
        case .split:
            guard source == nil, !m.cutInFlight, !m.interview.busy else { return true }
            guard m.playhead >= range.offset && m.playhead < range.offset+range.span else {
                note = ui("先点选区间里的剪切位置","Choose a cut point in this range")
                return true
            }
            m.focusArea(.timeline)
            if m.isPlaying { m.pause() }
            let n = m.project.clips.count
            m.splitAtPlayhead()
            note = n == m.project.clips.count ? ui("此处没有可切开的片段","No editable clip here") : ui("已分割","Split")
        case .delete,.rippleDelete: return true
        default:return false
        }
        return true
    }

    // Media carried by a caption-only preview is the underlying source.
    // When a single sound or picture was requested, do not append its hidden partner.
    var soundOnly:Bool { layers.contains(.audio) && !layers.contains(.video) }
    var pictureOnly:Bool { layers == [.video] }
    var appendTitle:String {
        if soundOnly { return ui("追加音频","Add audio") }
        if pictureOnly { return ui("追加画面","Add video") }
        return ui("追加原片","Add source")
    }

    func append(on m:EditorModel) {
        guard let source,component.available(in:m),!m.cutInFlight,!m.interview.busy,
              let payload = m.markedPayload(id:source,from:range.lower,until:range.upper),
              m.validSourcePayload(payload,checkFile:true) else {
            note = ui("请重新检查入出点","Check the source range")
            return
        }
        let before = m.project.duration
        let length = m.payloadDuration(payload)
        let t = m.project.snapFrame(before)
        var clips = m.makeClips(payload,at:t,videoTrack:m.project.freeTrack(.video,start:t,duration:length) ?? TrackToken.newVideo,
                                audioTrack:m.project.freeTrack(.audio,start:t,duration:length) ?? TrackToken.newAudio)
        if soundOnly || pictureOnly {
            clips = clips.filter { $0.kind == (soundOnly ? .audio : .video) }
            for i in clips.indices { clips[i].linkID = nil }
        }
        guard !clips.isEmpty else { return }
        m.focusArea(.timeline)
        m.insert(clips)
        guard m.project.duration > before else { note = ui("未加入，请检查锁定状态","Check track locks");return }
        note = ui("已追加至 ","Added at ")+InterviewEvidence.clock(t)
        m.jumpContent(to:t)
    }
}

private struct AgentRangeCard:View {
    @ObservedObject var model:EditorModel
    @StateObject private var state:AgentRangeState
    @State private var progress = false
    init(model:EditorModel,component:AgentReplyComponent) {
        self.model = model
        _state = StateObject(wrappedValue:AgentRangeState(component,on:model))
    }

    var body:some View {
        let asset = model.project.asset(state.source)
        let playing = asset == nil ? model.isPlaying : progress && model.activeAgentPreviewID == state.component.id
        let r = state.range
        VStack(spacing:6) {
            HStack(spacing:4) {
                Image(systemName:asset == nil ? "rectangle.split.3x1" : asset?.kind == .audio ? "waveform" : "film")
                    .foregroundStyle(Theme.textDim)
                Text(asset?.name ?? model.timelineTitle).font(.system(size: WorkspaceTokens.TypeSize.control,weight:.semibold))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength:2)
                control("minus",.zoomOut,ui("缩小","Zoom out"))
                control("arrow.left.and.right",.zoomToFit,ui("适应范围","Fit range"))
                control("plus",.zoomIn,ui("放大","Zoom in"))
            }
            AgentRangeStrip(model:model,state:state)
                .frame(height:AgentRangeCanvas.height(model,state))
                .clipShape(RoundedRectangle(cornerRadius:6))
            HStack(spacing:3) {
                control(playing ? "pause.fill" : "play.fill",.playPause,playing ? ui("暂停","Pause") : ui("播放","Play"))
                if asset != nil {
                    mark("I",.setIn,ui("设入点","Mark in"))
                    mark("O",.setOut,ui("设出点","Mark out"))
                    control("xmark",.clearInOut,ui("清除入出点","Clear marks"))
                }
                Spacer(minLength:0)
                if asset != nil {
                    Button { state.append(on:model) } label:{
                        Label(state.appendTitle,systemImage:"plus")
                    }.disabled(model.interview.busy || model.cutInFlight)
                        .help(ui("将入出点之间的素材追加到时间线末尾","Append source between in and out points"))
                } else {
                    Button { state.focus();state.perform(.split,on:model) } label:{
                        Label(ui("分割","Split"),systemImage:"scissors")
                    }.disabled(model.interview.busy || model.cutInFlight)
                        .help(ui("在当前时间线播放头处分割","Split at the timeline playhead"))
                }
            }
            HStack(spacing:4) {
                Text(InterviewEvidence.clock(r.lower)+" – "+InterviewEvidence.clock(r.upper))
                    .monospacedDigit().fixedSize()
                Spacer(minLength:0)
                Text(state.note.isEmpty ? (asset == nil ? ui("同步时间线","Live timeline") :
                        String(format:ui("%.2f 秒","%.2f s"),r.upper-r.lower)) : state.note)
                    .lineLimit(1).truncationMode(.middle)
            }.font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim)
        }.font(.system(size: WorkspaceTokens.TypeSize.control)).foregroundStyle(Theme.text).padding(10)
            .onChange(of:model.cutStamp) { _,_ in state.updateDuration(model) }
            .onReceive(model.browser.$playing) { progress = $0 }
            .onReceive(model.browser.$range) { state.reactToPlayback(model,range:$0) }
    }

    private func control(_ symbol:String,_ action:ShortcutAction,_ label:String) -> some View {
        IconButton(symbol:symbol,size:28,help:label) { state.focus();state.perform(action,on:model) }
    }
    private func mark(_ title:String,_ action:ShortcutAction,_ label:String) -> some View {
        Button { state.focus();state.perform(action,on:model) } label:{
            Text(title).font(.system(size: WorkspaceTokens.TypeSize.support,weight:.semibold,design:.monospaced)).frame(width:WorkspaceTokens.Space.action,height:WorkspaceTokens.Space.action)
                .background(Theme.hover,in:RoundedRectangle(cornerRadius:6))
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}
