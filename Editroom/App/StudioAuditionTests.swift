import AVFoundation
import Foundation

extension SelfTest {
    /// Intentionally occupy the main thread of the isolated test app.
    /// Suspending an async task would still let its monitor sample normally.
    @MainActor private static func simulateMainQueueWork() {
        Thread.sleep(forTimeInterval:0.78)
    }

    /// Exercise a real two-clip preview while the UI misses a polling cycle.
    /// AVFoundation and the audio renderer continue on their own clocks.
    static func verifyAudition(_ movie:URL) async throws {
        let m = try await interviewFixture(movie)
        defer { m.stopInterviewPreview(); m.forgetSlot() }
        let original = m.project
        let e = try m.interviewEvidence(scope:.timeline)
        let s = m.interview
        for row in e.candidates.prefix(2) {
            try s.collect(ContentSelection(e.doc,row.words),on:m)
        }
        guard let d = s.draft, d.plan.segments.count == 2 else { throw MCPToolError("No audition fixture") }
        @MainActor func wait(_ predicate:() -> Bool) async throws {
            let limit = Date().addingTimeInterval(d.duration + 12)
            while !predicate() && Date() < limit { try await Task.sleep(for:.milliseconds(25)) }
            try verifyStudio(predicate(), "monitor reaches expected playback state")
        }
        try s.preview(on:m)
        try await wait { (m.interviewMonitor?.engine.currentTime ?? 0) > 0.22 }
        guard let monitor = m.interviewMonitor else { throw MCPToolError("Monitor stopped") }
        monitor.seek(to:d.duration-0.4)
        monitor.play()
        try await wait { m.interviewMonitor == nil }
        try verifyStudio(!s.canApply && s.draft?.heard.isEmpty == true && m.project == original && s.problem != nil,
                         "seek to the end never approves skipped audio")

        try s.preview(on:m,segment:d.plan.segments[0].id)
        try await wait { (m.interviewMonitor?.engine.currentTime ?? 0) > 0.2 }
        guard let partial = m.interviewMonitor else { throw MCPToolError("No partial preview") }
        partial.seek(to:0.45)
        partial.play()
        try await wait { m.interviewMonitor == nil }
        try verifyStudio(!s.canApply && s.draft?.heard.isEmpty == true && s.problem != nil,
                         "sub-second seek does not grant a completed segment")

        try s.preview(on:m)
        try await wait { (m.interviewMonitor?.engine.currentTime ?? 0) > 0.2 }
        guard let engine = m.interviewMonitor?.engine else { throw MCPToolError("No preview clock") }
        let before = engine.currentTime
        let soundStart = engine.audio.timelineTime(atHost:CMClockGetTime(CMClockGetHostTimeClock()))
        simulateMainQueueWork()
        let after = engine.currentTime
        let soundEnd = engine.audio.timelineTime(atHost:CMClockGetTime(CMClockGetHostTimeClock()))
        log(String(format:"46B preview gap picture %.3f → %.3f, sound %.3f → %.3f",before,after,soundStart ?? -1,soundEnd ?? -1))
        try verifyStudio(after-before > 0.55 && (soundEnd ?? 0)-(soundStart ?? 0) > 0.55,
                         "both clocks advance during a delayed main queue sample")
        try await wait { m.interviewMonitor == nil }
        try verifyStudio(s.canApply && s.draft?.heard.count == 2 && m.project == original && s.problem == nil,
                         "continuous sound under a delayed observer credits both complete clips")
    }
}
