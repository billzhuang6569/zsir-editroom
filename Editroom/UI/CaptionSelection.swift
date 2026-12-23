import SwiftUI
import AppKit

/// Per-window pointer state. A precise drag never interpolates through an animation.
struct CaptionMovement {
    let id:UUID
    let center:CGPoint
    let offset:CGFloat
    var snappedX = false
    var snappedY = false

    static func aligned(_ distance:CGFloat, wasAligned:Bool, bypass:Bool) -> Bool {
        !bypass && abs(distance) <= (wasAligned ? 10 : 6)
    }
    mutating func resolve(_ translation:CGSize, in frame:CGSize, bypass:Bool) -> CGPoint {
        var x = center.x + translation.width
        var y = center.y + translation.height
        snappedX = Self.aligned(x-frame.width/2,wasAligned:snappedX,bypass:bypass)
        snappedY = Self.aligned(y-frame.height/2,wasAligned:snappedY,bypass:bypass)
        if snappedX { x = frame.width/2 }
        if snappedY { y = frame.height/2 }
        return CGPoint(x:min(1,max(0,(x+offset)/frame.width)),y:min(0.975,max(0.025,y/frame.height)))
    }
}

extension EditorModel {
    func cancelCaptionMove() {
        guard captionMove != nil else { return }
        discardLive()
        captionMove = nil
        captionDragCancelled = true
    }
    func nudgeCaption(_ code:UInt16,far:Bool) -> Bool {
        guard editingCaptionPosition, let track = currentCaptionTrack, !captionReadOnly, !isPlaying,
              let place = visibleCaptionBoxes(at:playhead).first(where:{$0.layer.trackID == track.id}) else { return false }
        let step:CGFloat = far ? 10 : 1
        let x:CGFloat = code == 123 ? -step : code == 124 ? step : 0
        let y:CGFloat = code == 125 ? step : code == 126 ? -step : 0
        let anchor = track.style.alignment == .left ? place.glyph.minX : track.style.alignment == .right ? place.glyph.maxX : place.glyph.midX
        let w = CGFloat(project.width), h = CGFloat(project.height)
        setCaptionStyle {
            $0.x = min(1,max(0,(anchor+x)/w))
            $0.y = min(0.975,max(0.025,(place.glyph.midY+y)/h))
        }
        return true
    }
}

/// Hit the typographic rectangle returned by the compositor, not an approximate
/// full-width strip. The overlay exists in the canvas coordinate space, never in export.
struct CaptionSelection: View {
    @ObservedObject var model:EditorModel
    @ObservedObject var clock:Clock
    let frame:CGSize
    @State private var hovered: UUID?
    @State private var mouseDown = false
    private var sx:CGFloat { frame.width/CGFloat(model.project.width) }
    private var sy:CGFloat { frame.height/CGFloat(model.project.height) }

    private func select(_ id: UUID) {
        model.focusArea(.timeline)
        model.selectCaptionTrack(id)
        model.focusCaptions()
        model.editingCaptionPosition = true
    }
    private func drag(_ value:DragGesture.Value,_ placed:CaptionPlacement,_ track:CaptionTrack) {
        if !mouseDown {
            mouseDown = true
            model.captionDragCancelled = false
            select(track.id)
            guard !model.captionReadOnly else { return }
            let bounds = placed.glyph
            let offset = track.style.alignment == .left ? -bounds.width/2 : track.style.alignment == .right ? bounds.width/2 : 0
            model.captionMove = CaptionMovement(id:track.id,center:CGPoint(x:bounds.midX*sx,y:bounds.midY*sy),offset:offset*sx)
        }
        guard !model.captionDragCancelled, var state = model.captionMove, state.id == track.id else { return }
        let point = state.resolve(value.translation,in:frame,bypass:NSEvent.modifierFlags.contains(.option))
        model.captionMove = state
        model.setCaptionStyle(live:true,settles:false) { $0.x = point.x; $0.y = point.y }
    }
    @ViewBuilder private func handle(_ placed:CaptionPlacement,_ track:CaptionTrack) -> some View {
        let active = model.currentCaptionTrack?.id == track.id
        let selected = active && (model.captionsFocused || !model.captionSelection.isEmpty || model.editingCaptionPosition)
        let show = selected || hovered == track.id || model.captionMove?.id == track.id
        let rect = placed.box.applying(CGAffineTransform(scaleX:sx,y:sy)).insetBy(dx:-3,dy:-2)
        Rectangle().fill(Color.clear).contentShape(Rectangle())
            .overlay {
                if show {
                    Rectangle().stroke(Color.black.opacity(0.64),lineWidth:2)
                    Rectangle().stroke(placed.conflict ? Theme.accent : .white,
                                       style:StrokeStyle(lineWidth:1,dash:track.locked ? [3,2] : []))
                }
            }
            .frame(width:max(18,rect.width),height:max(14,rect.height))
            .onHover { on in
                if on { hovered = track.id } else if hovered == track.id { hovered = nil }
            }
            .onTapGesture { select(track.id) }
            .highPriorityGesture(
                DragGesture(minimumDistance:2,coordinateSpace:.named("viewer"))
                    .onChanged { drag($0,placed,track) }
                    .onEnded { _ in
                        mouseDown = false
                        if model.captionMove?.id == track.id { model.commitLive() }
                        model.captionMove = nil
                        model.captionDragCancelled = false
                    }
            )
            .position(x:rect.midX,y:rect.midY)
            .zIndex(active ? 2 : 1)
            .help(track.locked ? ui("字幕轨已锁定","Track locked") : ui("拖动整轨字幕，按住 ⌥ 暂停吸附","Move this caption track. Hold ⌥ to bypass snapping"))
            .accessibilityLabel(track.name)
    }
    var body:some View {
        let visible = model.visibleCaptionBoxes(at:Double(clock.frame)/model.project.fps)
        ZStack(alignment:.topLeading) {
            ForEach(model.project.captionTracks) { track in
                if let placed = visible.first(where:{$0.layer.trackID == track.id}) { handle(placed,track) }
            }
            if let move = model.captionMove {
                if move.snappedX {
                    Rectangle().fill(Theme.accent).frame(width:1,height:frame.height)
                        .position(x:frame.width/2,y:frame.height/2).allowsHitTesting(false)
                }
                if move.snappedY {
                    Rectangle().fill(Theme.accent).frame(width:frame.width,height:1)
                        .position(x:frame.width/2,y:frame.height/2).allowsHitTesting(false)
                }
            }
            let conflicts = visible.filter(\.conflict).compactMap { $0.layer.trackID.flatMap(model.project.captionTrack)?.name }
            if model.captionMove != nil || !conflicts.isEmpty {
                let note = conflicts.isEmpty ? (model.currentCaptionTrack?.name ?? "") + ui(" · 整轨"," · Entire track") :
                    ui("检查位置 · ","Check placement · ") + conflicts.joined(separator:" · ")
                Text(note).font(.system(size:11.5,weight:.medium)).foregroundStyle(Color.white)
                    .padding(.horizontal,9).padding(.vertical,5).background(Color.black.opacity(0.72),in:RoundedRectangle(cornerRadius:6))
                    .padding(8).allowsHitTesting(false).zIndex(3)
            }
        }
        .frame(width:frame.width,height:frame.height,alignment:.topLeading)
        .onDisappear {
            if model.captionMove != nil { model.cancelCaptionMove() }
            mouseDown = false
        }
    }
}
