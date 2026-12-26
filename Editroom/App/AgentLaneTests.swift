import Foundation

extension SelfTest {
    static func checkAgentLane() throws {
        let raw = try JSONSerialization.jsonObject(with: Data("""
        [
          {"kind":"range","frame":60,"endFrame":180,"label":"  原句  ","detail":"覆盖切点"},
          {"kind":"marker","frame":120,"label":"切点"},
          {"kind":"marker","frame":300,"label":"结尾"}
        ]
        """.utf8))
        let items = try AgentLane.parseItems(raw, endFrame: 300)
        try verifyStudio(items.map(\.frame) == [60, 120, 300] && items[0].label == "原句" && items[0].endFrame == 180,
                         "Agent annotations preserve frame boundaries and tool order")
        let empty = try AgentLane.parseItems([], endFrame: 0)
        try verifyStudio(empty.isEmpty, "An empty annotation group clears the lane")
        for invalid in [
            #"[{"kind":"marker","frame":true,"label":"boolean"}]"#,
            #"[{"kind":"marker","frame":2.25,"label":"fraction"}]"#,
            #"[{"kind":"marker","frame":"5","label":"string"}]"#,
            #"[{"kind":"marker","frame":-1,"label":"negative"}]"#,
            #"[{"kind":"marker","frame":301,"label":"out of bounds"}]"#,
            #"[{"kind":"marker","frame":10,"endFrame":null,"label":"point with end"}]"#,
            #"[{"kind":"range","frame":4,"endFrame":4,"label":"empty"}]"#,
            #"[{"kind":"range","frame":4,"endFrame":301,"label":"range out of bounds"}]"#,
            #"[{"kind":"range","frame":4,"label":"missing end"}]"#,
            #"[{"kind":"marker","frame":4,"label":" " }]"#,
            #"[{"kind":"marker","frame":4,"label":"text","detail":5}]"#
        ] {
            let value = try JSONSerialization.jsonObject(with: Data(invalid.utf8))
            try verifyStudio((try? AgentLane.parseItems(value, endFrame: 300)) == nil, "Rejected Agent annotation \(invalid)")
        }
        let large = Array(repeating: ["kind": "marker", "frame": 10, "label": "text"], count: AgentLane.maxItems + 1)
        try verifyStudio((try? AgentLane.parseItems(large, endFrame: 300)) == nil, "Agent lane bounds the annotation group")

        let geometry = AgentLaneGeometry(width: 150, pointsPerSecond: 30, scrollX: 90, fps: 30)
        let marks = geometry.marks(for: items)
        try verifyStudio(marks.map(\.anchor) == [-30, 30] && marks[0].band == 0...90,
                         "Agent range clips at the viewport edge and keeps its real frame anchor")
        try verifyStudio(AgentLaneGeometry.details(at: 30, selected: marks[1], among: marks).map(\.id) == [1, 0],
                         "A point above an overlapping range gives both annotations in its detail")
        let zoomed = AgentLaneGeometry(width: 240, pointsPerSecond: 60, scrollX: 90, fps: 30).marks(for: items)
        try verifyStudio(zoomed.map(\.anchor) == [30, 150], "Agent anchors follow the same horizontal zoom and scroll as media")
        let narrow = AgentLaneGeometry(width: 200, pointsPerSecond: 0.1, scrollX: 0, fps: 30).marks(for: items)
        try verifyStudio(narrow[0].band.upperBound - narrow[0].band.lowerBound >= 2 &&
                         narrow[0].hit.upperBound - narrow[0].hit.lowerBound >= 8,
                         "Short Agent ranges keep a visible anchor and a mouse hit target")
        try verifyStudio(TimelineLayout.trackTop(hasAgentLane: false) == TimelineLayout.ruler &&
                         TimelineLayout.trackTop(hasAgentLane: true) == TimelineLayout.ruler + TimelineLayout.agentRow,
                         "Track content only moves down while the current Agent lane is visible")
    }
}
