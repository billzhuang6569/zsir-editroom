import Foundation

extension SelfTest {
    static func checkWordRangeTools() throws {
        let e = try frameFixture([(0,10,"Earlier."),(10,10,"Keep"),(20,10,"this."),
                                  (30,10,"Continue"),(40,10,"here."),(50,10,"Later.")])
        let picks = [
            ["first":e.ids[5],"last":e.ids[5]],
            ["first":e.ids[1],"last":e.ids[4],"reason":"Preserve both parts of the answer."]
        ]
        for external in [false,true] {
            let turn = InterviewTurn(evidence:e,prompt:"",external:external)
            let context = try turn.call("get_context",[:])
            try verifyStudio(context["maxDurationMs"] == nil,"selection context has no implicit duration")
            let request:[String:Any] = ["ranges":picks,"resultSetID":turn.wireResultSetID]
            let first = try turn.call("search_segments",["mode":"transcript","limit":2])
            let last = try turn.call("search_segments",["mode":"transcript","offset":4])
            let firstWords = first["items"] as? [[String:Any]] ?? []
            let lastWords = last["items"] as? [[String:Any]] ?? []
            try verifyStudio(firstWords.compactMap { $0["token"] as? String } == Array(e.ids[0..<2]) &&
                             lastWords.compactMap { $0["token"] as? String } == Array(e.ids[4..<6]) &&
                             first["nextOffset"] as? Int == 2 && last["nextOffset"] == nil,
                             "transcript exposes every token in source order with a stable paging cursor")
            try verifyStudio((try? turn.call("present_segments",request)) == nil && turn.selected.isEmpty,
                             "having both endpoints cannot authorize unseen interior words")
            _ = try turn.call("search_segments",["mode":"transcript","offset":2,"limit":2,"resultSetID":turn.wireResultSetID])
            let wrong = request.merging(["resultSetID":"stale"]) { _,new in new }
            let fabricated:[String:Any] = ["ranges":[["first":"made-up","last":e.ids[4]]],"resultSetID":turn.wireResultSetID]
            let reverse:[String:Any] = ["ranges":[["first":e.ids[4],"last":e.ids[1]]],"resultSetID":turn.wireResultSetID]
            try verifyStudio((try? turn.call("present_segments",wrong)) == nil &&
                             (try? turn.call("present_segments",fabricated)) == nil &&
                             (try? turn.call("present_segments",reverse)) == nil,
                             "wrong result sets, invented tokens and reversed bounds are rejected")
            let answer = try turn.call("present_segments",request)
            try verifyStudio(turn.selected.map(\.words) == [5..<6,1..<5] &&
                             turn.selected.map(\.text) == [e.doc.text(5..<6),e.doc.text(1..<5)] &&
                             turn.selected[1].reason == picks[1]["reason"] &&
                             answer["timelineChanged"] as? Bool == false,
                             "exact quotes can cross candidate boundaries and retain playback order and reason")
            let board = try AgentBoard(evidence:e,selected:turn.selected)
            try verifyStudio(board.rows.map(\.candidate) == turn.selected,"exact quotes resolve into existing source-backed cards")
        }

        let scoped = try InterviewEvidence(project:e.project,doc:e.doc,
            scope:.excerpts([ContentSelection(e.doc,0..<2),ContentSelection(e.doc,4..<6)]),stamp:e.stamp)
        let within = InterviewTurn(evidence:scoped,prompt:"")
        _ = try within.call("get_context",[:])
        let page = try within.call("search_segments",["mode":"transcript"])
        let words = page["items"] as? [[String:Any]] ?? []
        let acrossGap:[String:Any] = ["ranges":[["first":e.ids[1],"last":e.ids[4]]],"resultSetID":within.wireResultSetID]
        try verifyStudio(words.compactMap { $0["token"] as? String } == [e.ids[0],e.ids[1],e.ids[4],e.ids[5]] &&
                         (try? within.call("present_segments",acrossGap)) == nil,
                         "disjoint selections restrict both the readable transcript and the returned range")

        let other = try frameFixture([(1,10,"Different file."),(20,10,"Its next sentence.")])
        let mixed = InterviewTurn(evidence:e,prompt:"",others:[other])
        _ = try mixed.call("get_context",[:])
        _ = try mixed.call("search_segments",["mode":"transcript"])
        let crossSource:[String:Any] = ["ranges":[["first":e.ids[1],"last":other.ids[1]]],"resultSetID":mixed.wireResultSetID]
        try verifyStudio((try? mixed.call("present_segments",crossSource)) == nil,
                         "reading multiple sources does not grant permission to join them inside one quote")
        let separate:[String:Any] = ["ranges":[["first":other.ids[0],"last":other.ids[0]],picks[1]],"resultSetID":mixed.wireResultSetID]
        _ = try mixed.call("present_segments",separate)
        try verifyStudio(mixed.selected.first?.id.hasPrefix("r2.p.") == true &&
                         mixed.selected.last?.id.hasPrefix("r1.p.") == true,
                         "separate exact quotes from different sources retain their document and order")

        var doc = e.doc
        doc.words[0].end = doc.words[1].start + 0.001
        let overlapping = try InterviewEvidence(project:e.project,doc:doc,scope:.timeline,stamp:e.stamp)
        try verifyStudio((try? overlapping.exactQuote(first:overlapping.ids[1],last:overlapping.ids[3])) == nil,
                         "a quote cannot start inside another word")

        doc = e.doc
        for i in 3..<doc.words.count { doc.words[i].owner = UUID().uuidString }
        let cuts = try InterviewEvidence(project:e.project,doc:doc,scope:.timeline,stamp:e.stamp)
        try verifyStudio((try? cuts.exactQuote(first:cuts.ids[1],last:cuts.ids[4])) == nil,
                         "a quote cannot cross a media occurrence boundary")
    }
}
