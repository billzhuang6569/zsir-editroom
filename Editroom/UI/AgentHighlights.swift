import SwiftUI
import Combine

extension EditorModel {
    /// Subscribe to the active timeline's selection, not to every keystroke in
    /// the composer. Switching tabs also disconnects the previous hover source.
    var agentMarkUpdates: AnyPublisher<Void,Never> {
        $interview.map { s in
            s.$board.map { _ in () }.merge(with:s.pointer.$hover.removeDuplicates().map { _ in () })
        }.switchToLatest().receive(on:DispatchQueue.main).eraseToAnyPublisher()
    }

    func agentMarkRects(source: UUID?, width: CGFloat, x: (Double) -> CGFloat) -> [(CGRect,Bool)] {
        guard let list = interview.board, list.evidence.stamp == cutStamp else { return [] }
        var lines: [(CGRect,Bool)] = []
        let time = list.evidence.time
        for row in list.rows where row.item.selection.assetID == source {
            for range in row.frames {
                let left = x(time.seconds(range.lowerBound)), right = x(time.seconds(range.upperBound))
                guard right > 0, left < width else { continue }
                let a = max(0,left), b = min(width,max(left+1,right))
                let active = row.id == interview.pointer.hover
                lines.append((CGRect(x:a,y:0,width:max(0,b-a),height:1.5),active))
            }
        }
        return lines
    }

    func drawAgentMarks(source: UUID?, width: CGFloat, x: (Double) -> CGFloat) {
        let lines = agentMarkRects(source:source,width:width,x:x)
        guard !lines.isEmpty else { return }
        for (box,active) in lines {
            Theme.NS.accent.withAlphaComponent(active ? 1 : 0.42).setFill()
            box.fill(using:.sourceOver)
        }
    }
}

/// One small mark on the referenced asset, in both grid and list. Selecting a
/// timeline quote does not mark all the media used to build that timeline.
struct AgentAssetDot: View {
    @ObservedObject var session: InterviewSession
    let asset: UUID
    let stamp: CutStamp
    var body: some View {
        if let list = session.board, list.evidence.stamp == stamp, list.rows.contains(where:{ $0.item.selection.assetID == asset }) {
            Circle().fill(Theme.accent).frame(width:7,height:7)
                .overlay(Circle().stroke(.black.opacity(0.65),lineWidth:1))
                .padding(5).allowsHitTesting(false)
                .accessibilityLabel(ui("Agent 选中了 \(list.count) 段","Agent selected \(list.count) clips"))
        }
    }
}
