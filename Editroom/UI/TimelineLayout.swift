import AppKit

/// Vertical arrangement of the timeline, shared by the canvas and the track headers.
struct TimelineLayout {
    static let ruler: CGFloat = 26
    static let agentRow: CGFloat = 36
    static let zone: CGFloat = 26
    static let gap: CGFloat = 1
    static let divider: CGFloat = 9

    static func trackTop(hasAgentLane: Bool) -> CGFloat {
        ruler + (hasAgentLane ? agentRow : 0)
    }
    /// The track headers' column: as it always was, and wider once a track in the project has a name (or while one's
    /// being typed), to show it beside the track's number ("A1 · Voice"). Nobody who doesn't name tracks loses any timeline.
    @MainActor static func headerWidth(_ model: EditorModel) -> CGFloat {
        let p = model.project
        return model.namingTrack != nil || p.videoTracks.contains { $0.name != nil } || p.audioTracks.contains { $0.name != nil } ? 232 : 176
    }

    struct Row {
        let track: Track
        let index: Int
        let y: CGFloat
        let height: CGFloat
    }

    private(set) var rows: [Row] = []
    /// The caption track's row, at the top, when the sequence has one.
    struct CaptionRow:Identifiable {
        let track:CaptionTrack
        let index:Int
        let y:CGFloat
        var id:UUID { track.id }
    }
    private(set) var captionRows:[CaptionRow] = []
    func caption(at y:CGFloat) -> CaptionRow? {
        captionRows.first { y >= $0.y && y < $0.y + Self.captionRow }
    }
    private(set) var videoZoneY: CGFloat = 0
    private(set) var dividerY: CGFloat = 0
    private(set) var audioZoneY: CGFloat = 0
    private(set) var contentHeight: CGFloat = 0

    /// Height everything except the track rows takes up.
    static let fixedHeight = zone * 2 + divider
    static let captionRow: CGFloat = 30

    /// Height the caption track takes above the video tracks (none without one).
    static func captionSpace(_ project: Project) -> CGFloat { CGFloat(project.captionTracks.count) * (captionRow + gap) }

    init(project: Project, rowHeight: CGFloat) {
        var y: CGFloat = 0
        for (index,track) in project.captionTracks.enumerated() {
            captionRows.append(CaptionRow(track:track,index:index,y:y))
            y += Self.captionRow + Self.gap
        }
        videoZoneY = y
        y += Self.zone
        for (i, t) in project.videoTracks.enumerated().reversed() {
            rows.append(Row(track: t, index: i, y: y, height: rowHeight))
            y += rowHeight + Self.gap
        }
        dividerY = y
        y += Self.divider
        for (i, t) in project.audioTracks.enumerated() {
            rows.append(Row(track: t, index: i, y: y, height: rowHeight))
            y += rowHeight + Self.gap
        }
        audioZoneY = y
        y += Self.zone
        contentHeight = y
    }

    /// Vertical band (content coordinates) for a track id, including the "new track" placeholders.
    func band(for trackID: UUID) -> (y: CGFloat, height: CGFloat)? {
        if trackID == TrackToken.newVideo { return (videoZoneY + 2, Self.zone - 4) }
        if trackID == TrackToken.newAudio { return (audioZoneY + 2, Self.zone - 4) }
        guard let row = rows.first(where: { $0.track.id == trackID }) else { return nil }
        return (row.y, row.height)
    }
}

/// Project-frame geometry shared by the Agent band's visual anchors and hit targets.
struct AgentLaneGeometry {
    struct Mark: Identifiable, Equatable {
        let id: Int
        let kind: AgentLane.Kind
        let anchor: CGFloat
        let band: ClosedRange<CGFloat>
        let hit: ClosedRange<CGFloat>
    }

    let width: CGFloat
    let pointsPerSecond: CGFloat
    let scrollX: CGFloat
    let fps: Double

    func marks(for items: [AgentLane.Item]) -> [Mark] {
        guard width > 0, fps > 0, pointsPerSecond > 0 else { return [] }
        func x(_ frame: Int) -> CGFloat { CGFloat(Double(frame) / fps) * pointsPerSecond - scrollX }
        return items.enumerated().compactMap { index, item -> Mark? in
            let anchor = x(item.frame)
            if let end = item.endFrame {
                let right = x(end)
                guard right > 0, anchor < width else { return nil }
                let start = max(0, anchor)
                let band = start...min(width, max(start + 2, right))
                let padding = max(0, (16 - (band.upperBound - band.lowerBound)) / 2)
                let hit = max(0, band.lowerBound - padding)...min(width, band.upperBound + padding)
                return Mark(id: index, kind: .range, anchor: anchor, band: band, hit: hit)
            }
            guard (0...width).contains(anchor) else { return nil }
            let hit = max(0, anchor - 10)...min(width, anchor + 10)
            return Mark(id: index, kind: .marker, anchor: anchor, band: anchor...anchor, hit: hit)
        }
    }

    static func details(at x: CGFloat, selected mark: Mark, among marks: [Mark]) -> [Mark] {
        [mark] + marks.filter { $0.id != mark.id && $0.hit.contains(x) }
    }
}

/// NSMenuItem that runs a closure.
final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, enabled: Bool = true, checked: Bool = false, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        isEnabled = enabled
        state = checked ? .on : .off
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { handler() }
}

enum Cursors {
    static let cut: NSCursor = {
        let size = NSSize(width: 24, height: 24)
        let image = NSImage(size: size, flipped: false) { rect in
            let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
            guard let symbol = NSImage(systemSymbolName: "scissors", accessibilityDescription: nil)?
                .withSymbolConfiguration(config) else { return false }
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.9)
            shadow.shadowBlurRadius = 2
            shadow.shadowOffset = .zero
            shadow.set()
            let s = symbol.size
            symbol.draw(in: NSRect(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2, width: s.width, height: s.height))
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 12, y: 12))
    }()
}
