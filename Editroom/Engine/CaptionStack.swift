import AppKit
import CoreImage

/// One geometry contract in upright output pixels for the video compositor,
/// transparent export and the preview's hit targets. CI itself has a bottom origin.
struct CaptionPlacement {
    var layer:CaptionLayer
    var image:CIImage
    var box:CGRect
    var glyph:CGRect
    var conflict = false
    mutating func shift(_ dy:CGFloat) {
        let y = dy.rounded()
        image = image.transformed(by:CGAffineTransform(translationX:0,y:-y))
        box = box.offsetBy(dx:0,dy:y)
        glyph = glyph.offsetBy(dx:0,dy:y)
    }
}

enum CaptionStack {
    static func compose(_ layers:[CaptionLayer],output:CGSize) -> [CaptionPlacement] {
        var active = layers.compactMap { CaptionRenderer.placed($0,output:output) }
        guard !active.isEmpty else { return [] }
        let unit = min(output.width,output.height)/1080
        let space = 9*unit, margin = output.height*0.048
        if active.count > 1 {
            var occupied = active.filter(\.layer.pinned).map(\.box)
            var bottom = output.height - margin
            for i in active.indices.reversed() where !active[i].layer.pinned {
                let box = active[i].box
                var pos = min(output.height*0.892,bottom-box.height/2)
                var placed = box.offsetBy(dx:0,dy:pos-box.midY)
                for other in occupied.sorted(by:{$0.midY > $1.midY}) where placed.insetBy(dx:0,dy:-space).intersects(other) {
                    pos = other.minY - space - box.height/2
                    placed = box.offsetBy(dx:0,dy:pos-box.midY)
                }
                let dy = max(margin + box.height/2,pos) - box.midY
                active[i].shift(dy)
                bottom = active[i].box.minY - space
                occupied.append(active[i].box)
            }
        }
        for i in active.indices {
            let box = active[i].box
            let outside = box.minX < -0.5 || box.maxX > output.width+0.5 || box.minY < -0.5 || box.maxY > output.height+0.5
            let overlap = active.indices.contains { j in i != j && box.intersects(active[j].box) }
            active[i].conflict = outside || overlap
        }
        return active
    }

    static func layers(_ p:Project,transcript:(MediaAsset)->Transcript?) -> [CaptionLayer] {
        p.captionTracks.filter { !$0.hidden }.flatMap { track in
            let blocks = CaptionLayout.blocks(p,track:track.id,transcript:transcript)
            return CaptionRenderer.layers(blocks,style:track.style,pinned:track.isPlaced)
        }
    }
}

extension CaptionTrack {
    var isPlaced:Bool { manuallyPlaced ?? (style.x != nil || abs(style.y-CaptionStyle().y)>0.00001) }
}

extension EditorModel {
    func visibleCaptionBoxes(at time:Double) -> [CaptionPlacement] {
        var layers = [CaptionLayer]()
        for track in project.captionTracks where !track.hidden {
            let list = blocks(on:track.id)
            var left = 0, right = list.count
            while left < right {
                let i = (left+right)/2
                if list[i].end <= time { left = i+1 } else { right = i }
            }
            guard list.indices.contains(left), list[left].start <= time else { continue }
            let steps = CaptionRenderer.layers([list[left]],style:track.style,pinned:track.isPlaced)
            if let layer = steps.first(where:{ $0.start <= time && $0.end > time }) { layers.append(layer) }
        }
        return CaptionStack.compose(layers,output:CGSize(width:project.width,height:project.height))
    }
}
