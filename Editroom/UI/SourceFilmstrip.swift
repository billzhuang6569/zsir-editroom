import AppKit
import Combine
import SwiftUI

/// The browser's scale never changes the asset grid or the main timeline.
struct SourceShelf: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var browser: SourceBrowser
    let width: CGFloat
    let short: Bool
    @Binding var zoom: Double?
    private var tight: Bool { width < 600 }

    var body: some View {
        if let asset = browser.target, model.sourceReviewID == asset.id {
            let r = browser.range
            let placed = floor((r.upper-r.lower)*model.project.fps+1e-7) / model.project.fps
            let fps = asset.fps > 0 ? asset.fps : model.project.fps
            VStack(spacing: 4) {
                SourceStrip(model:model,state:browser)
                    .frame(height:short ? 43 : 60)
                    .clipShape(RoundedRectangle(cornerRadius:5))
                    .help(ui("悬停浏览，单击定位。拖动两端设定范围，拖黄色选段到时间线。⌘± 缩放。","Skim to preview, click to seek. Drag the handles to trim or the range to the timeline. ⌘± zooms."))
                HStack(spacing:2) {
                    sourceInfo(asset,r,fps,placed)
                        .frame(maxWidth:.infinity,alignment:.leading)
                    if !tight { icon("backward.frame.fill",ui("上一帧 (←)","Previous frame (←)"),.stepBack) }
                    Button { route(.playPause) } label: {
                        Image(systemName:browser.playing ? "pause.fill" : "play.fill")
                            .font(.system(size:13,weight:.semibold)).offset(x:browser.playing ? 0 : 1)
                            .foregroundStyle(Theme.onText).frame(width:30,height:30).background(Theme.text,in:Circle())
                    }.buttonStyle(.plain).accessibilityLabel(browser.playing ? ui("暂停素材","Pause source") : ui("播放素材","Play source"))
                    if !tight { icon("forward.frame.fill",ui("下一帧 (→)","Next frame (→)"),.stepForward) }
                    sourceActions(asset,r,fps,placed)
                        .frame(maxWidth:.infinity,alignment:.trailing)
                }.frame(height:32).lineLimit(1)
            }.frame(width:width)
        }
    }

    private func sourceInfo(_ asset:MediaAsset,_ r:SourceRange,_ fps:Double,_ placed:Double) -> some View {
        HStack(spacing:4) {
            IconButton(symbol:"arrow.uturn.backward",size:28,help:ui("回到时间线 (Esc)","Return to the timeline (Esc)")) {
                model.finishSourceReview()
            }
            AudioStreamMenu(model: model, asset: asset, compact: true).fixedSize()
            if width > 400 {
                VStack(alignment:.leading,spacing:1) {
                    HStack(spacing:6) {
                        Text(Timecode.string(r.time,fps:fps))
                            .font(Theme.mono(12.5,.medium)).foregroundStyle(Theme.text)
                        if width > 535 {
                            Text(r.marked ? ui("选段","Range") : "/")
                                .font(.system(size:11)).foregroundStyle(Theme.textDim)
                            Text(Timecode.short(placed)).font(Theme.mono(11,.regular))
                                .foregroundStyle(placed == 0 || r.marked ? Theme.accent : Theme.textDim)
                                .help(String(format:ui("选段 %.3f – %.3f 秒，共 %.3f 秒","Range %.3f – %.3f s · %.3f s"),r.lower,r.upper,placed))
                        }
                    }
                    if width > 595 {
                        Text(asset.name).font(.system(size:11)).foregroundStyle(Theme.textDim)
                            .truncationMode(.middle).help(asset.name)
                    }
                }
            }
        }
    }

    private func sourceActions(_ asset:MediaAsset,_ r:SourceRange,_ fps:Double,_ placed:Double) -> some View {
        HStack(spacing:2) {
            ForEach([true,false],id:\.self) { first in
                let on = (first ? r.start : r.end) != nil
                let help = first ? ui("设置入点","Mark in") : ui("设置出点（包含当前帧）","Mark out (includes this frame)")
                Button { route(first ? .setIn : .setOut) } label: {
                    HStack(spacing:4) {
                        Text(first ? "I" : "O").font(Theme.mono(12,.medium))
                        if width >= 926 {
                            Text(Timecode.string(first ? r.lower : r.upper,fps:fps))
                                .font(Theme.mono(10.5,.regular))
                        }
                    }.fixedSize()
                    .foregroundStyle(on ? Theme.text : Theme.textDim)
                    .padding(.horizontal,6).frame(minWidth:28,minHeight:28)
                    .background(on ? Theme.ink.opacity(0.14) : Theme.field,in:RoundedRectangle(cornerRadius:5))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).help(help).accessibilityLabel(help)
            }
            if width > 400 { icon("xmark",ui("清除入出点","Clear range"),.clearInOut).disabled(!r.marked) }
            if !tight {
                Divider().frame(height:14).padding(.horizontal,4)
                icon("minus",ui("缩小素材","Zoom out of source"),.zoomOut)
                icon("arrow.left.and.right",ui("适配素材","Fit source"),.zoomToFit)
                icon("plus",ui("放大素材","Zoom into source"),.zoomIn)
            }
            IconButton(symbol:"plus.rectangle.on.rectangle",size:28,help:ui("追加选段到时间线末尾","Append range to timeline")) {
                model.addSource(asset.id,append:true)
            }.disabled(placed <= 0)
            Menu {
                Text(asset.name)
                Text("I  "+Timecode.string(r.lower,fps:fps)+"   O  "+Timecode.string(r.upper,fps:fps))
                Text(String(format:ui("选段 %.2f 秒 · %.0f×","Selection %.2f s · %.0f×"),placed,r.zoom))
                Divider()
                Button(ui("清除入出点","Clear range")) { route(.clearInOut) }.disabled(!r.marked)
                Button(ui("回到素材开头","Go to source start")) { route(.goToStart) }
                Button(ui("前往素材末尾","Go to source end")) { route(.goToEnd) }
                Button(ui("放大素材","Zoom into source")) { route(.zoomIn) }
                Button(ui("缩小素材","Zoom out of source")) { route(.zoomOut) }
                Button(ui("适配素材","Fit source")) { route(.zoomToFit) }
                Menu(ui("预览缩放","Viewer zoom")) {
                    Button(ui("适应","Fit")) { zoom = nil }
                    ForEach([25,50,100,200],id:\.self) { percent in
                        Button("\(percent)%") { zoom = Double(percent)/100 }
                    }
                }
                Button(model.viewerOnly ? ui("退出全屏","Exit full screen") : ui("全屏预览","Full screen")) { model.toggleViewerFullScreen() }
            } label: { Image(systemName:"ellipsis").frame(width:26,height:28) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(ui("素材预览选项","Source preview options"))
        }
    }

    private func route(_ a: ShortcutAction) {
        model.performSource(a)
    }
    private func icon(_ symbol:String,_ help:String,_ action:ShortcutAction) -> some View {
        IconButton(symbol:symbol,size:28,help:help) { route(action) }
    }
}

private struct SourceStrip: NSViewRepresentable {
    let model: EditorModel
    @ObservedObject var state: SourceBrowser
    func makeNSView(context: Context) -> SourceStripView {
        SourceStripView(model)
    }
    func updateNSView(_ view: SourceStripView, context: Context) {
        view.needsDisplay = true
    }
    static func dismantleNSView(_ view: SourceStripView, coordinator: ()) { view.finish() }
}

/// The strip takes pointer capture for range edits. Only the body starts a
/// native drag; a sub-threshold click in the same place still seeks.
final class SourceStripView: NSView, NSDraggingSource {
    private weak var model: EditorModel?
    private var agentMarks: AnyCancellable?
    private var origin: NSPoint?
    private enum Part { case head, tail, body, cursor }
    private var part: Part?
    private var snapshot: SourceRange?
    private var event: NSEvent?
    private var scrollTimer: Timer?
    private var hoverArea: NSTrackingArea?
    private let gold = NSColor(hex:0xFFD266)
    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    init(_ model: EditorModel) {
        self.model = model
        super.init(frame:.zero)
        agentMarks = model.agentMarkUpdates.sink { [weak self] in
            guard let self else { return }
            self.setNeedsDisplay(NSRect(x:0,y:0,width:self.bounds.width,height:2))
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel(ui("源素材入出点","Source range"))
        model.media.onSourceStripUpdate = { [weak self] in self?.needsDisplay = true }
        model.browser.onRedraw = { [weak self] in self?.needsDisplay = true }
    }
    required init?(coder: NSCoder) { nil }
    override func becomeFirstResponder() -> Bool {
        model?.focusSourceControls()
        return true
    }
    override func accessibilityPerformIncrement() -> Bool { model?.performSource(.stepForward) ?? false }
    override func accessibilityPerformDecrement() -> Bool { model?.performSource(.stepBack) ?? false }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = hoverArea { removeTrackingArea(old) }
        let a = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow,.inVisibleRect,.mouseEnteredAndExited,.mouseMoved],owner:self,userInfo:nil)
        hoverArea = a
        addTrackingArea(a)
    }
    private func x(_ t:Double, in r:SourceRange) -> CGFloat { (t-r.offset) * bounds.width / r.span }
    private func t(_ x:Double, in r:SourceRange) -> Double { r.offset + max(0,min(1,x / max(1,bounds.width))) * r.span }
    private func hit(_ p:NSPoint,_ r:SourceRange) -> Part {
        if p.y < 14 { return .cursor }
        let a = x(r.lower,in:r), b = x(r.upper,in:r)
        if abs(p.x-a) <= 7 || abs(b-p.x) <= 7 { return abs(p.x-a) <= abs(b-p.x) ? .head : .tail }
        return p.x > a && p.x < b ? .body : .cursor
    }
    override func mouseEntered(with e:NSEvent) { mouseMoved(with:e) }
    override func mouseMoved(with e:NSEvent) {
        guard let model, let id = model.sourceReviewID, id == model.browser.target?.id else { return }
        let state = model.browser
        let p = convert(e.locationInWindow,from:nil)
        state.pointer = min(1,max(0,p.x / max(1,bounds.width)))
        if part == nil && !state.playing && !model.contentSession.auditioning {
            let old = state.range.cursor
            state.seek(t(p.x,in:state.range),reveal:false)
            if old != state.range.cursor || model.sourcePreview.current?.asset.id != id {
                state.show(model)
                needsDisplay = true
            }
        }
        switch hit(p,state.range) {
        case .head,.tail: NSCursor.resizeLeftRight.set()
        case .cursor: NSCursor.crosshair.set()
        case .body: NSCursor.openHand.set()
        }
    }
    override func mouseExited(with e:NSEvent) { model?.browser.pointer = nil; NSCursor.arrow.set() }
    override func mouseDown(with e:NSEvent) {
        guard let model else { return }
        model.contentSession.stop()
        window?.makeFirstResponder(self)
        model.focusSourceControls()
        model.browser.stop()
        origin = convert(e.locationInWindow, from:nil)
        snapshot = model.browser.range
        part = hit(origin!, model.browser.range)
        if part == .cursor { move(e) }
    }
    override func mouseDragged(with e:NSEvent) {
        guard let model, let origin,let part,let id = model.browser.target?.id else { return }
        if part == .body {
            let pos = convert(e.locationInWindow,from:nil)
            guard hypot(pos.x-origin.x,pos.y-origin.y) >= 4 else { return }
            let token = model.beginSourceDrag([id])
            let item = NSDraggingItem(pasteboardWriter:token)
            let rect = NSRect(x:origin.x-44,y:origin.y-18,width:88,height:36)
            let frame = model.media.posters[id] ?? NSImage(systemSymbolName:"waveform",accessibilityDescription:nil)
            item.setDraggingFrame(rect,contents:frame)
            finish()
            beginDraggingSession(with:[item],event:e,source:self)
        } else { move(e) }
    }
    private func move(_ e:NSEvent, tick:Bool = false) {
        guard let model,let part else { return }
        event = e
        let p = convert(e.locationInWindow,from:nil)
        var r = model.browser.range
        let direction:Double = p.x < 10 ? -1 : p.x > bounds.width-10 ? 1 : 0
        if direction != 0 && r.zoom > 1 && part != .body {
            if tick { r.offset = min(r.lastOffset,max(0,r.offset+direction*r.span*0.016)) }
            if scrollTimer == nil {
                let timer = Timer(timeInterval:1.0/30,repeats:true) { [weak self] _ in
                    MainActor.assumeIsolated { if let self, let e = self.event { self.move(e,tick:true) } }
                }
                RunLoop.main.add(timer, forMode:.common)
                scrollTimer = timer
            }
        } else { scrollTimer?.invalidate();scrollTimer = nil }
        r.cursor = r.grid.index(t(p.x,in:r))
        if part == .head { r.cursor = min((r.end ?? r.grid.count)-1,r.cursor); r.start = r.cursor }
        if part == .tail { r.cursor = max(r.start ?? 0,r.cursor); r.end = r.cursor+1 }
        model.browser.range = r
        model.browser.show(model)
        needsDisplay = true
    }
    override func mouseUp(with e:NSEvent) {
        if part == .body { move(e) }
        finish()
    }
    override func cancelOperation(_ sender: Any?) {
        if let snapshot, let model { model.browser.range = snapshot;model.browser.show(model) }
        finish()
    }
    var trackingRange: Bool { part != nil }
    func finish() {
        origin = nil; snapshot = nil; part = nil; event = nil
        scrollTimer?.invalidate();scrollTimer = nil
    }
    override func scrollWheel(with e:NSEvent) {
        guard let model else { return }
        var r = model.browser.range
        let delta = abs(e.scrollingDeltaX)>abs(e.scrollingDeltaY) ? e.scrollingDeltaX : e.scrollingDeltaY
        r.offset = max(0,min(r.lastOffset,r.offset - delta*r.span/max(1,bounds.width)))
        model.browser.range = r
    }
    func draggingSession(_ session:NSDraggingSession,sourceOperationMaskFor context:NSDraggingContext) -> NSDragOperation { context == .withinApplication ? .copy : [] }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill();bounds.fill()
        guard let model, let a = model.browser.target, bounds.width > 0 else { return }
        let r = model.browser.range, w = bounds.width, h = bounds.height, ruler:CGFloat = 15
        let band = NSRect(x:0,y:ruler,width:w,height:h-ruler)
        if a.kind == .video {
            let n = Int(ceil(w / 68))
            let tile = w / CGFloat(n)
            let delta = r.span / Double(n)
            for i in 0...n {
                let index = floor(r.offset / delta)+Double(i)
                let time = min(r.grid.duration, index*delta)
                let box = NSRect(x:x(time,in:r), y:ruler, width:tile+0.5, height:band.height)
                if let frame = model.media.thumbnail(asset:a.id,time:min(r.grid.duration-0.00001,time+delta*0.5)) {
                    NSImage(cgImage:frame,size:box.size).draw(in:box,from:.zero,operation:.copy,fraction:1,respectFlipped:true,hints:nil)
                }
            }
        }
        if let wf = model.media.waveform(a.id, audioStreamID: a.audioStreamID), !wf.peaks.isEmpty {
            let base:CGFloat = a.kind == .audio ? band.midY : h-7
            let amplitude:CGFloat = a.kind == .audio ? band.height/2-1 : 6
            NSColor.black.withAlphaComponent(0.46).setFill()
            NSRect(x:0,y:base-amplitude,width:w,height:amplitude*2).fill()
            NSColor.white.withAlphaComponent(0.87).setFill()
            for i in 0..<Int(w) {
                let j = max(0,min(wf.peaks.count-1,Int(t(Double(i),in:r)*wf.peaksPerSecond)))
                let height = max(0.4, min(1,CGFloat(wf.peaks[j])) * amplitude)
                NSRect(x:CGFloat(i),y:base-height,width:1,height:height*2).fill()
            }
        }
        let attrs:[NSAttributedString.Key:Any] = [.font:NSFont.monospacedDigitSystemFont(ofSize:10,weight:.regular),.foregroundColor:NSColor.white]
        for i in 0..<max(1,Int(w/76)) {
            let xx = CGFloat(i)*w/CGFloat(max(1, Int(w/76))), tm = t(xx,in:r)
            let text = r.span < 12 ? String(format:"%.3fs",tm) : String(format:"%02d:%02d",Int(tm)/60,Int(tm)%60)
            (text as NSString).draw(at:NSPoint(x:xx+3,y:1),withAttributes:attrs)
        }
        let l = x(r.lower,in:r), b = x(r.upper,in:r)
        NSColor.black.withAlphaComponent(0.58).setFill()
        NSRect(x:0,y:ruler,width:max(0,l),height:band.height).fill()
        NSRect(x:max(0,b),y:ruler,width:max(0,w-b),height:band.height).fill()
        gold.setStroke()
        let edge = NSBezierPath(rect:NSRect(x:l+1,y:ruler+1,width:max(1,b-l-2),height:band.height-2))
        edge.lineWidth = 2; edge.stroke()
        gold.setFill()
        for xx in [l,b-5] { NSRect(x:xx,y:band.midY-7,width:5,height:14).fill() }
        NSColor.white.setFill()
        NSRect(x:x(r.time,in:r)-0.75,y:0,width:1.5,height:h).fill()
        model.drawAgentMarks(source:a.id,width:w) { self.x($0,in:r) }
        setAccessibilityValue(Timecode.string(r.time,fps:a.fps > 0 ? a.fps : 30))
    }
}
