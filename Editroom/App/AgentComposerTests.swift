import AppKit

extension SelfTest {
    static func checkComposerSuggestion() throws {
        guard TestRuntime.background else { throw MCPToolError("Background only") }
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:270,height:100),
                              styleMask:[.borderless],backing:.buffered,defer:false)
        let field = AssistantTextView(frame:NSRect(x:0,y:0,width:270,height:100))
        window.isReleasedWhenClosed = false
        window.contentView = field
        defer { window.orderOut(nil); window.contentView = nil }

        func press(_ code:UInt16,_ text:String,_ modifiers:NSEvent.ModifierFlags = []) throws {
            guard let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:modifiers,
                                             timestamp:ProcessInfo.processInfo.systemUptime,
                                             windowNumber:window.windowNumber,context:nil,characters:text,
                                             charactersIgnoringModifiers:text,isARepeat:false,keyCode:code)
            else { throw MCPToolError("Could not create composer key event") }
            window.sendEvent(event)
        }

        let example = "保留第一句，把后两句对调给我看。"
        let first = AssistantTextView.Suggestion(messageID:UUID(),text:example)
        field.suggestion = first
        var sent = 0
        field.send = { sent += 1 }
        _ = window.makeFirstResponder(nil)
        try press(48,"\t")
        try verifyStudio(field.string.isEmpty && sent == 0,"Tab outside the composer never accepts the suggestion")
        try verifyStudio(window.makeFirstResponder(field) && field.availableSuggestion == first,
                         "the focused empty composer shows the latest suggestion")
        try press(48,"\t")
        try verifyStudio(field.string == example && field.selectedRange() == NSRange(location:(example as NSString).length,length:0)
                         && sent == 0 && field.availableSuggestion == nil,
                         "Tab inserts editable text at the caret without sending")
        try press(36,"\r",.shift)
        try verifyStudio(field.string == example+"\n" && sent == 0,"Shift-Return inserts a newline")
        let newer = AssistantTextView.Suggestion(messageID:UUID(),text:"只预览一次。")
        field.suggestion = newer
        try verifyStudio(field.string == example+"\n" && field.availableSuggestion == nil,
                         "a newer suggestion cannot replace a draft")
        try press(36,"\r")
        try verifyStudio(sent == 1,"Return sends only after explicit input")

        field.string = ""
        field.setSelectedRange(NSRange(location:0,length:0))
        try press(53,"\u{1b}")
        try verifyStudio(field.string.isEmpty && field.availableSuggestion == nil && window.firstResponder === field,
                         "Escape dismisses the suggestion and keeps composer focus")
        field.suggestion = newer
        try verifyStudio(field.availableSuggestion == nil,"repainting the same suggestion preserves dismissal")
        field.suggestion = .init(messageID:UUID(),text:newer.text)
        try verifyStudio(field.availableSuggestion != nil,"the same sentence can be suggested again in a later turn")
        try press(49," ")
        try verifyStudio(field.string == " " && field.availableSuggestion == nil && sent == 1,
                         "focused Space types normally and hides the suggestion")

        field.string = ""
        field.setSelectedRange(NSRange(location:0,length:0))
        field.setMarkedText("组字",selectedRange:NSRange(location:2,length:0),
                            replacementRange:NSRange(location:NSNotFound,length:0))
        try verifyStudio(field.hasMarkedText() && field.availableSuggestion == nil,"IME composition takes precedence")
        try press(48,"\t")
        try verifyStudio(field.string != newer.text && sent == 1,"IME Tab cannot accept or send a suggestion")
        field.unmarkText()
        field.string = "自己输入"
        field.setSelectedRange(NSRange(location:4,length:0))
        try press(48,"\t",.shift)
        try verifyStudio(field.string.hasPrefix("自己输入") && !field.string.contains(newer.text) && sent == 1,
                         "Shift-Tab cannot overwrite a draft")
        TestRuntime.verify()
    }
}
