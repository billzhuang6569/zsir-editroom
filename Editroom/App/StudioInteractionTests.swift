import AppKit
import SwiftUI
import QuartzCore

extension SelfTest {
    /// Exercise an actual NSClipView. Neither system preferences nor a user's project
    /// are touched. The window remains behind the user's work.
    static func verifyCaptionScroll(_ m:EditorModel) async throws {
        let reading = CaptionReading()
        reading.follows = true
        reading.center = false
        let controller = CaptionTable.Coordinator(m,reading)
        let scroll = controller.makeScroll()
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:356,height:338),styleMask:[.borderless],backing:.buffered,defer:false)
        window.contentView = scroll
        window.isReleasedWhenClosed = false
        TestRuntime.mount(window)
        defer { controller.finish();window.orderOut(nil);window.contentView = nil }
        guard let table = scroll.documentView as? NSTableView,let sample = m.captionBlocks.first else {
            throw MCPToolError("No caption table")
        }
        let rows:[CaptionBlock] = (0..<10000).map { n in
            var row = sample
            row.cueKey = String(n)
            row.start = Double(n)*2
            row.end = row.start + 1.75
            return row
        }
        let before = CACurrentMediaTime()
        controller.apply(rows,filtering:false)
        scroll.layoutSubtreeIfNeeded()
        let layout = CACurrentMediaTime()-before
        func visible(_ n:Int) -> Bool {
            let a = table.rect(ofRow:n),b = scroll.contentView.bounds
            return a.minY >= b.minY-1 && a.maxY <= b.maxY+1
        }
        func loop(_ start:Int, _ count:Int) {
            for i in start..<(start+count) { m.clock.update(time:Double(i)/30,fps:30) }
        }
        // The clock traverses every video frame, independently of SwiftUI renders.
        let tick = CACurrentMediaTime()
        loop(0,6001)
        let elapsed = CACurrentMediaTime() - tick
        try verifyStudio(visible(100) && table.numberOfRows == 10000 && table.subviews.count < 100,
                         "10,000 virtual rows follow 6,001 frames with bounded views")
        log(String(format:"46B list initial %.2f ms, 6,001 clock ticks %.2f ms, %d subviews",layout*1000,elapsed*1000,table.subviews.count))
        (scroll as? CaptionTable.Scroll)?.manual?()
        scroll.contentView.scroll(to:.zero)
        loop(6001,361)
        try verifyStudio(visible(0) && reading.browsing,"manual browsing survives clock changes")
        m.scrub(to:32.2)
        try verifyStudio(visible(16) && !reading.browsing,"timeline scrub immediately resumes following")
        reading.center = true
        m.seek(to:44.25)
        let middle = table.rect(ofRow:22).midY
        try verifyStudio(abs(scroll.contentView.bounds.midY-middle) <= 1,"center follows the actual row height")
        reading.follows = false
        m.seek(to:0)
        try verifyStudio(visible(22) && !visible(0),"explicit follow off survives a seek")
        reading.follows = true
        reading.resume?()
        try verifyStudio(visible(0),"return to current clamps at the first cue")
        controller.apply(rows,filtering:true)
        m.seek(to:55)
        try verifyStudio(visible(0),"search is not displaced by a seek")
        controller.apply(rows,filtering:false)
        try verifyStudio(visible(27),"closing search replays the pending seek")
        m.clock.update(time:19998.4,fps:30)
        try verifyStudio(visible(9999),"center mode respects the last row")
        m.seek(to:1)
    }

    static func verifyCaptionEditor(_ m:EditorModel,_ window:NSWindow,_ original:[CaptionBlock]) async throws {
        func key(_ code:UInt16,_ value:String,_ flags:NSEvent.ModifierFlags = []) throws -> NSEvent {
            guard let e = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,timestamp:ProcessInfo.processInfo.systemUptime,
                windowNumber:window.windowNumber,context:nil,characters:value,charactersIgnoringModifiers:value,isARepeat:false,keyCode:code)
                else { throw MCPToolError("No keyboard event") }
            return e
        }
        func focus() throws -> CaptionNativeText {
            guard let v = window.firstResponder as? CaptionNativeText else { throw MCPToolError("Could not find first responder") }
            return v
        }
        func settle() async throws { try await Task.sleep(for:.milliseconds(110)) }
        let v = try focus()
        let undo = try v.performKeyEquivalent(with:key(6,"z",.command))
        try await settle()
        let restored = try focus()
        try verifyStudio(undo && m.captionBlocks == original && restored.selectedRange().location == 4,"native undo restores row and caret")
        let redo = try restored.performKeyEquivalent(with:key(6,"z",[.command,.shift]))
        try await settle()
        let next = try focus()
        try verifyStudio(redo && next.string == "做剪辑" && next.selectedRange().location == 0,"native redo restores split and caret")
        _ = try next.performKeyEquivalent(with:key(6,"z",.command))
        try await settle()
        for position in [0,(original[0].text as NSString).length] {
            let text = try focus()
            text.setSelectedRange(NSRange(location:position,length:0))
            text.keyDown(with:try key(36,"\r"))
            try await settle()
            let draft = try focus()
            log("46B boundary \(position) length=\(draft.string.count) original=\(m.captionBlocks == original) at=\(draft.selectedRange().location)")
            try verifyStudio(draft.string.isEmpty && m.captionBlocks == original,"boundary Return creates editable temporary row")
            draft.keyDown(with:try key(53,"\u{1b}"))
            try await settle()
            m.captionEditRequest = original[0].id
            try await settle()
            try verifyStudio(m.captionBlocks == original,"Escape removes empty draft without an edit")
        }
        let text = try focus()
        text.setSelectedRange(NSRange(location:2,length:0))
        text.setMarkedText("组字",selectedRange:NSRange(location:2,length:0),replacementRange:NSRange(location:NSNotFound,length:0))
        try verifyStudio(text.hasMarkedText(),"native composition starts")
        var captured = false
        let accept = text.accept
        text.accept = { _ in captured = true }
        text.keyDown(with:try key(36,"\r"))
        try verifyStudio(!captured && m.captionBlocks == original,"IME confirmation bypasses split")
        text.unmarkText()
        text.accept = accept
        text.keyDown(with:try key(53,"\u{1b}"))
        try await settle()
        window.makeFirstResponder(nil)
        try verifyStudio(m.captionBlocks == original,"composition cancellation leaves caption data unchanged")
    }
}
