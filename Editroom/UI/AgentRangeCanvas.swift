import SwiftUI
import AppKit
import Combine

struct AgentRangeStrip:NSViewRepresentable {
    @ObservedObject var model:EditorModel
    @ObservedObject var state:AgentRangeState
    func makeNSView(context:Context) -> AgentRangeCanvas { AgentRangeCanvas(model,state) }
    func updateNSView(_ view:AgentRangeCanvas,context:Context) { view.needsDisplay = true }
}

@MainActor
final class AgentRangeCanvas:NSView {
    weak var model:EditorModel?
    let state:AgentRangeState
    private var updates = Set<AnyCancellable>()
    private let ruler:CGFloat = 20
    private enum Lane { case video(UUID?),audio(UUID?),captions(UUID?) }
    private var targets:[(NSRect,UUID)] = []
    private var downs:NSPoint?
    private var active:UUID?
    override var acceptsFirstResponder:Bool { true }
    override var isFlipped:Bool { true }

    init(_ model:EditorModel,_ state:AgentRangeState) {
        self.model = model;self.state = state
        super.init(frame:.zero)
        state.canvas = self
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel(state.source == nil ? ui("时间线区间","Timeline range") : ui("素材入出点","Source range"))
        model.media.inlineVisualUpdates.sink { [weak self] in self?.needsDisplay = true }.store(in:&updates)
        if state.source == nil {
            model.clock.$frame.sink { [weak self] _ in self?.needsDisplay = true }.store(in:&updates)
        }
    }
    required init?(coder:NSCoder) { nil }
    override func becomeFirstResponder() -> Bool { needsDisplay = true;return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true;return true }
    override func accessibilityPerformIncrement() -> Bool { model.map { handle(.stepForward,on:$0) } ?? false }
    override func accessibilityPerformDecrement() -> Bool { model.map { handle(.stepBack,on:$0) } ?? false }
    func handle(_ action:ShortcutAction,on model:EditorModel) -> Bool {
        guard self.model === model, model.agentPanelOpen, window != nil else { return false }
        return state.perform(action,on:model)
    }

    private static func lanes(_ model:EditorModel,_ state:AgentRangeState) -> [Lane] {
        if state.source != nil {
            return state.layers.map { layer in
                switch layer { case .video:return .video(nil);case .audio:return .audio(nil);case .captions:return .captions(nil) }
            }
        }
        let p = model.project
        let tracks = Set(p.clips.map(\.trackID))
        var lanes:[Lane] = p.captionTracks.filter { !$0.hidden }.map { .captions($0.id) }
        for t in p.videoTracks.reversed() where tracks.contains(t.id) { lanes.append(.video(t.id)) }
        for t in p.audioTracks where tracks.contains(t.id) { lanes.append(.audio(t.id)) }
        return lanes
    }
    static func height(_ m:EditorModel,_ s:AgentRangeState) -> CGFloat {
        let lanes = Self.lanes(m,s)
        return max(64,20+lanes.reduce(CGFloat.zero) { h,lane in
            switch lane { case .video:return h+40; case .audio:return h+24;case .captions:return h+23 }
        })
    }

    private func time(_ point:NSPoint) -> Double {
        state.range.offset+Double(min(1,max(0,point.x/max(1,bounds.width))))*state.range.span
    }
    private func x(_ t:Double) -> CGFloat { CGFloat((t-state.range.offset)/state.range.span)*bounds.width }

    override func mouseDown(with event:NSEvent) {
        guard let m = model else { return }
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow,from:nil)
        downs = p; state.note = ""
        active = targets.first(where:{ $0.0.contains(p) })?.1
        state.scrub(time(p),on:m)
    }
    override func mouseDragged(with event:NSEvent) {
        guard let m = model else { return }
        let p = convert(event.locationInWindow,from:nil)
        if let downs, abs(p.x-downs.x)>2 { active = nil }
        state.scrub(time(p),on:m)
    }
    override func mouseUp(with event:NSEvent) {
        defer { downs = nil;active = nil }
        guard let m = model,state.source == nil,state.component.available(in:m) else { return }
        if let active,let clip = m.project.clip(active) {
            if m.tool == .cut {
                if !m.project.isLocked(clip.trackID) && !m.interview.busy && !m.cutInFlight { m.split(clip:active,at:m.playhead) }
            } else {
                let linked = m.project.linked([active])
                m.selection = event.modifierFlags.contains(.shift) ? m.selection.symmetricDifference(linked) : linked
            }
        } else if let downs, downs.y >= ruler { m.selection = [] }
    }
    override func scrollWheel(with event:NSEvent) {
        if event.modifierFlags.contains(.command), let m = model {
            let delta = event.scrollingDeltaY
            if delta != 0 { _ = state.perform(delta>0 ? .zoomIn : .zoomOut,on:m) }
        } else if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            let r = state.range
            state.range.offset = min(r.lastOffset,max(0,r.offset-event.scrollingDeltaX*r.span/max(1,bounds.width)))
        } else { enclosingScrollView?.scrollWheel(with:event) }
    }
    override func draw(_ dirtyRect:NSRect) {
        Theme.NS.bg.setFill();bounds.fill();targets = []
        guard let m = model,bounds.width > 8,state.range.span > 0 else { return }
        let r = state.range
        let lanes = Self.lanes(m,state)
        let n = max(1,Int(bounds.width/86))
        for i in 0..<n {
            let left = CGFloat(i)*bounds.width/CGFloat(n)
            let t = r.offset+Double(i)/Double(n)*r.span
            let label = r.span < 12 ? String(format:"%.2f",t) : InterviewEvidence.clock(t)
            drawText(label,box:NSRect(x:left+4,y:3,width:82,height:15),color:Theme.NS.textDim)
        }
        var y = ruler
        for lane in lanes {
            let track:UUID?,height:CGFloat
            switch lane {
            case .captions(let key):
                let values = key.map { m.blocks(on:$0) } ?? m.inspectorRows(state.source)
                for row in values where row.end > r.offset && row.start < r.offset+r.span {
                    let l = max(0,x(row.start)),h = min(bounds.width,x(row.end))
                    let box = NSRect(x:l,y:y,width:max(1,h-l-1),height:21)
                    Theme.NS.textClip.setFill();NSBezierPath(roundedRect:box,xRadius:4,yRadius:4).fill()
                    if box.width > 20 { drawText(row.text,box:box.insetBy(dx:3,dy:3),color:Theme.NS.text) }
                }
                y += 23;continue
            case .video(let key):track = key;height = 40
            case .audio(let key):track = key;height = 24
            }
            let area = NSRect(x:0,y:y,width:bounds.width,height:height-2)
            Theme.NS.lane.setFill();area.fill()
            if let source = state.source {
                drawMedia(m,source:source,clip:nil,lane:lane,rect:area)
            } else if let track {
                for clip in m.project.clips where clip.trackID == track && clip.end > r.offset && clip.start < r.offset+r.span {
                    let l = max(0,x(clip.start)),h = min(bounds.width,x(clip.end))
                    let box = NSRect(x:l,y:y,width:max(1,h-l-1),height:area.height)
                    drawMedia(m,source:clip.assetID,clip:clip,lane:lane,rect:box)
                    targets.append((box,clip.id))
                }
                if let t = m.project.track(track), t.locked || t.hidden || (t.kind == .audio && !m.project.isAudible(t)) {
                    Theme.NS.bg.withAlphaComponent(0.62).setFill();area.fill()
                    if t.locked { drawText(ui("锁定","Locked"),box:area.insetBy(dx:5,dy:4),color:Theme.NS.textDim) }
                }
            }
            y += height
        }
        let l = x(r.lower),h = x(r.upper)
        let shade = Theme.NS.bg.withAlphaComponent(0.62)
        shade.setFill()
        NSRect(x:0,y:ruler,width:min(bounds.width,max(0,l)),height:bounds.height-ruler).fill()
        NSRect(x:max(0,h),y:ruler,width:max(0,bounds.width-max(h,0)),height:bounds.height-ruler).fill()
        Theme.NS.snap.setFill()
        let start = max(0,l), end = min(h,bounds.width)
        if end > start { NSRect(x:start,y:ruler,width:end-start,height:1.5).fill() }
        for edge in [l,h] where edge >= 0 && edge <= bounds.width {
            NSRect(x:min(edge,bounds.width-1),y:ruler,width:1,height:bounds.height-ruler).fill()
        }
        let cursor = x(state.source == nil ? m.playhead : r.time)
        if cursor >= 0 && cursor <= bounds.width {
            Theme.NS.accent.setFill()
            NSRect(x:max(0,cursor-0.5),y:0,width:1.5,height:bounds.height).fill()
            NSBezierPath(roundedRect:NSRect(x:cursor-3,y:0,width:6,height:7),xRadius:1.5,yRadius:1.5).fill()
        }
        if window?.firstResponder === self {
            Theme.NS.selection.withAlphaComponent(0.75).setStroke()
            NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:6,yRadius:6).stroke()
        }
    }

    private func drawText(_ value:String,box:NSRect,color:NSColor) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (value as NSString).draw(in:box,withAttributes:[.font:NSFont.monospacedDigitSystemFont(ofSize:11,weight:.medium),
                                                         .foregroundColor:color,.paragraphStyle:style])
    }

    private func drawMedia(_ m:EditorModel,source:UUID?,clip:Clip?,lane:Lane,rect:NSRect) {
        guard !rect.isEmpty else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let shape = NSBezierPath(roundedRect:rect,xRadius:4,yRadius:4)
        shape.addClip()
        func at(_ x:CGFloat) -> Double {
            let t = time(.init(x:x,y:0))
            guard let clip else { return t }
            return clip.sourceTime(at:clip.playsBackwards ? clip.end-(t-clip.start) : t)
        }
        switch lane {
        case .video:
            Theme.NS.video.setFill();rect.fill()
            if let source {
                let n = max(1,Int(ceil(rect.width/64))),tile = rect.width/CGFloat(n)
                for i in 0..<n {
                    let box = NSRect(x:rect.minX+tile*CGFloat(i),y:rect.minY,width:tile+0.5,height:rect.height)
                    if let image = m.media.thumbnail(asset:source,time:max(0,at(box.midX))) {
                        let ratio = max(box.width/CGFloat(image.width),box.height/CGFloat(image.height))
                        let size = NSSize(width:CGFloat(image.width)*ratio,height:CGFloat(image.height)*ratio)
                        NSGraphicsContext.saveGraphicsState()
                        box.clip()
                        NSImage(cgImage:image,size:size).draw(in:NSRect(x:box.midX-size.width/2,y:box.midY-size.height/2,width:size.width,height:size.height),
                            from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
                        NSGraphicsContext.restoreGraphicsState()
                    }
                }
            } else if let clip { drawText(clip.text.string,box:rect.insetBy(dx:4,dy:4),color:Theme.NS.text) }
        case .audio:
            Theme.NS.audio.setFill();rect.fill()
            let stream = clip == nil ? m.project.asset(source)?.audioStreamID : clip?.audioStreamID
            if let source, let wave = m.media.waveform(source, audioStreamID: stream), !wave.peaks.isEmpty {
                Theme.NS.text.withAlphaComponent(0.78).setFill()
                for i in 0..<Int(rect.width) {
                    let x = rect.minX+CGFloat(i)
                    let j = min(wave.peaks.count-1,max(0,Int(at(x)*wave.peaksPerSecond)))
                    let height = max(0.5,min(1,CGFloat(wave.peaks[j]))*(rect.height/2-1))
                    NSRect(x:x,y:rect.midY-height,width:1,height:2*height).fill()
                }
            }
        case .captions:break
        }
        if let clip,m.selection.contains(clip.id) {
            Theme.NS.selection.setStroke();shape.lineWidth = 3;shape.stroke()
        }
    }
}
