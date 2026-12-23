import SwiftUI
import AppKit
import CoreImage
import QuartzCore

/// Offline preview harness. Uses the real renderer and hit targets on a neutral
/// matte so the caption controls can be checked without Metal screen capture.
private struct StudioCaptionCanvas:View {
    @ObservedObject var m:EditorModel
    let size:CGSize
    let context:CIContext
    private var composite:CGImage? {
        let placements = m.visibleCaptionBoxes(at:Double(m.clock.frame)/m.project.fps)
        let base = CIImage(color:CIColor(red:0.23,green:0.25,blue:0.28))
        let image = placements.reduce(base) { result,next in next.image.composited(over:result) }
        return context.createCGImage(image,from:CGRect(x:0,y:0,width:m.project.width,height:m.project.height))
    }
    var body:some View {
        ZStack {
            if let composite {
                Image(decorative:composite,scale:1).resizable().frame(width:size.width,height:size.height).allowsHitTesting(false)
            }
            CaptionSelection(model:m,clock:m.clock,frame:size)
        }.frame(width:size.width,height:size.height).coordinateSpace(name:"viewer")
    }
}

extension SelfTest {
    static func verifyPreviewPointer(_ url:URL,dir:URL) async throws {
        let m = try await interviewFixture(url)
        defer { m.forgetSlot() }
        let size = CGSize(width:768,height:432)
        m.seek(to:0.75)
        m.duplicateCaptionTrack()
        guard let original = m.project.captions, let alternate = m.currentCaptionTrack, alternate.id != original.id,
              let second = m.captionBlocks.first else { throw MCPToolError("no alternate") }
        m.setCaptionText(second,to:"Let’s talk about cost.")
        m.setCaptionStyle { $0.size = 48 }
        m.selectCaptionTrack(original.id)
        let baseline = m.project
        let overlay = StudioCaptionCanvas(m:m,size:size,context:CIContext())
        try await studioSnapshot(overlay,width:size.width,height:size.height,url:dir.appendingPathComponent("before.jpg"),dragSurface:true) { view in
            guard let window = view.window, let placed = m.visibleCaptionBoxes(at:Double(m.clock.frame)/m.project.fps)
                .first(where:{ $0.layer.trackID == original.id }) else { throw MCPToolError("no rendered caption") }
            TestRuntime.enableLocalDragEvents(window)
            try await Task.sleep(for:.milliseconds(100))
            var number = 0
            @MainActor func send(_ kind:NSEvent.EventType,_ p:CGPoint) throws {
                number += 1
                let point = view.convert(CGPoint(x:p.x,y:view.isFlipped ? p.y : size.height-p.y),to:nil)
                let flags:NSEvent.ModifierFlags = []
                guard let event = NSEvent.mouseEvent(with:kind,location:point,modifierFlags:flags,timestamp:CACurrentMediaTime(),
                    windowNumber:window.windowNumber,context:nil,eventNumber:number,clickCount:1,pressure:kind == .leftMouseUp ? 0:1)
                else { throw MCPToolError("no event") }
                window.sendEvent(event)
            }
            let origin = CGPoint(x:placed.glyph.midX*size.width/CGFloat(m.project.width),
                                 y:placed.glyph.midY*size.height/CGFloat(m.project.height))
            let target = CGPoint(x:size.width/2+3,y:size.height/2-3)
            let record = CommandLine.arguments.contains("--motion46")
            let frames = dir.appendingPathComponent("motion")
            var events:[(time:Double,file:String,stage:String)] = []
            var latencies = [Double]()
            @MainActor func picture(_ stage:String) throws {
                guard record else { return }
                if events.isEmpty { try FileManager.default.createDirectory(at:frames,withIntermediateDirectories:true) }
                let file = String(format:"frame%03d.jpg",events.count)
                let time = CACurrentMediaTime()
                try studioFrame(view,frames.appendingPathComponent(file))
                events.append((time,file,stage))
            }
            @MainActor func move(_ stage:String) async throws {
                if record {
                    try picture("start")
                    try await Task.sleep(for:.milliseconds(320))
                    try send(.leftMouseDown,origin)
                    for sample in 1...32 {
                        let t = CGFloat(sample)/32
                        let start = CACurrentMediaTime()
                        let x = origin.x + (target.x-origin.x)*t + sin(t * .pi)*102
                        try send(.leftMouseDragged,CGPoint(x:x,y:origin.y+(target.y-origin.y)*t))
                        view.layoutSubtreeIfNeeded()
                        latencies.append((CACurrentMediaTime()-start)*1000)
                        try await Task.sleep(for:.milliseconds(14))
                        try picture(stage)
                    }
                    try await Task.sleep(for:.milliseconds(350))
                    return
                }
                try send(.leftMouseDown,origin)
                try await Task.sleep(for:.milliseconds(25))
                try send(.leftMouseDragged,CGPoint(x:origin.x+2,y:origin.y-14))
                try await Task.sleep(for:.milliseconds(35))
                try send(.leftMouseDragged,target)
                try await Task.sleep(for:.milliseconds(60))
            }
            try await move("drag-before-cancel")
            try verifyStudio(m.captionMove?.id == original.id && m.captionMove?.snappedX == true && m.captionMove?.snappedY == true,
                             "real preview drag hits glyph and snaps on both axes")
            try studioFrame(view,dir.appendingPathComponent("guides.jpg"))
            m.cancelCaptionMove()
            try send(.leftMouseDragged,CGPoint(x:target.x+120,y:target.y-35))
            try send(.leftMouseUp,target)
            try await Task.sleep(for:.milliseconds(70))
            try verifyStudio(m.project == baseline && m.captionMove == nil,"cancel ignores later drag and mouse up")
            try picture("cancelled")
            try await move("drag-before-release")
            try send(.leftMouseUp,target)
            try await Task.sleep(for:.milliseconds(80))
            try studioFrame(view,dir.appendingPathComponent("released.jpg"))
            try verifyStudio(m.project.captions?.style.y == 0.5 && m.project.captionAlternates == baseline.captionAlternates &&
                             m.captionMove == nil,"drag changes exactly one track")
            try picture("released")
            if record { try await Task.sleep(for:.milliseconds(450)) }
            m.undo()
            try verifyStudio(m.project == baseline,"one undo for continuous pointer edit")
            if record { try await Task.sleep(for:.milliseconds(100)); try picture("undo") }
            m.toggleCaptionLock(original.id)
            let locked = m.project
            try await move("locked")
            try send(.leftMouseUp,target)
            try await Task.sleep(for:.milliseconds(60))
            try verifyStudio(m.project == locked && m.captionMove == nil,"locked preview track cannot move")
            if record {
                try picture("end")
                var concat = "ffconcat version 1.0\n", table = "seconds,file,action\n"
                for (index,event) in events.enumerated() {
                    let duration = index+1 == events.count ? 0.6 : events[index+1].time-event.time
                    concat += "file \(event.file)\noption framerate 1000\nduration \(duration)\n"
                    table += "\(event.time-events[0].time),\(event.file),\(event.stage)\n"
                }
                concat += "file \(events.last!.file)\noption framerate 1000\n"
                try concat.write(to:frames.appendingPathComponent("capture.ffconcat"),atomically:true,encoding:.utf8)
                try table.write(to:frames.appendingPathComponent("timing.csv"),atomically:true,encoding:.utf8)
                let sorted = latencies.prefix(64).sorted()
                log(String(format:"46B pointer event to layout, 64 inputs P95 %.2f ms, max %.2f ms (excludes hardware presentation)",sorted[60],sorted.last ?? 0))
            }
        }
    }
}
