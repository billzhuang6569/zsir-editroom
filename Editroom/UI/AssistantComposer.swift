import SwiftUI
import AppKit

/// IME consumes Return while marked text exists. For unmarked input the
/// composer sends on Return and inserts a real line break on Shift-Return.
final class AssistantTextView:NSTextView {
    weak var mentions:AgentMentionController?
    var send:(()->Void)?
    var pasteScript:((String)->Void)?
    var focusChanged:((Bool)->Void)?
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { focusChanged?(true) }
        return ok
    }
    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { focusChanged?(false) }
        return ok
    }
    override func keyDown(with event:NSEvent) {
        if !hasMarkedText(), mentions?.handle(event) == true { return }
        if event.keyCode == 53, !hasMarkedText() {
            mentions?.returnToEditor()
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 {
            if hasMarkedText() { super.keyDown(with:event); return }
            if event.modifierFlags.contains(.shift) { insertNewlineIgnoringFieldEditor(nil); return }
            send?()
            return
        }
        super.keyDown(with:event)
    }
    override func paste(_ sender:Any?) {
        if let value = NSPasteboard.general.string(forType:.string), value.count > 650 || value.utf8.count > 12000 {
            pasteScript?(value)
        } else { pasteAsPlainText(sender) }
    }
    override func deleteBackward(_ sender:Any?) {
        if !hasMarkedText(), mentions?.deleteToken(in:self) == true { return }
        super.deleteBackward(sender)
    }
}

struct AssistantComposer:NSViewRepresentable {
    @Binding var value:String
    @Binding var focused:Bool
    @Binding var height:CGFloat
    let limit:CGFloat
    let send:()->Void
    let attach:(String)->Void
    let mentions:AgentMentionController
    let editor:EditorModel
    let session:InterviewSession
    final class Coordinator:NSObject,NSTextViewDelegate {
        var parent:AssistantComposer
        init(_ p:AssistantComposer) { parent = p }
        func textDidChange(_ note:Notification) {
            guard let v = note.object as? AssistantTextView,!v.hasMarkedText() else { return }
            parent.value = v.string
            parent.mentions.updated(v,typing:true)
            resize(v)
        }
        func textViewDidChangeSelection(_ note:Notification) {
            guard let v = note.object as? AssistantTextView,!v.hasMarkedText() else { return }
            parent.mentions.updated(v,typing:false)
        }
        func resize(_ v:NSTextView) {
            guard let lm = v.layoutManager,let box = v.textContainer else { return }
            lm.ensureLayout(for:box)
            let h = max(23,min(parent.limit,ceil(lm.usedRect(for:box).height+3)))
            if abs(h-parent.height)>0.5 { parent.height = h }
        }
    }
    func makeCoordinator()->Coordinator { Coordinator(self) }
    func makeNSView(context:Context)->NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let v = AssistantTextView(frame:NSRect(x:0,y:0,width:240,height:23))
        v.drawsBackground = false
        v.isRichText = false;v.importsGraphics = false
        v.isAutomaticQuoteSubstitutionEnabled = false
        v.isAutomaticDashSubstitutionEnabled = false
        v.isAutomaticTextReplacementEnabled = false
        v.isContinuousSpellCheckingEnabled = false
        v.allowsUndo = true
        v.font = .systemFont(ofSize:13.5,weight:.regular)
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 21;style.maximumLineHeight = 21
        style.lineBreakStrategy = [.pushOut,.standard]
        v.defaultParagraphStyle = style
        v.textContainerInset = .zero;v.textContainer?.lineFragmentPadding = 0
        v.isHorizontallyResizable = false
        v.isVerticallyResizable = true
        v.maxSize = NSSize(width:1e6,height:1e6)
        v.autoresizingMask = [.width]
        v.textContainer?.widthTracksTextView = true
        v.delegate = context.coordinator
        v.mentions = mentions
        mentions.connect(v,editor:editor,session:session)
        v.setAccessibilityLabel(ui("剪辑指令","Editing request"))
        let handler = context.coordinator
        v.focusChanged = { [weak handler] on in
            DispatchQueue.main.async { [weak handler,weak v] in
                guard let v, (v.window?.firstResponder === v) == on else { return }
                handler?.parent.focused = on
                if !on { v.mentions?.close() }
            }
        }
        scroll.documentView = v
        return scroll
    }
    func updateNSView(_ scroll:NSScrollView,context:Context) {
        guard let v = scroll.documentView as? AssistantTextView else { return }
        context.coordinator.parent = self
        mentions.connect(v,editor:editor,session:session)
        v.textColor = Theme.NS.text;v.insertionPointColor = Theme.NS.text
        v.send = send;v.pasteScript = attach
        if !v.hasMarkedText(),v.string != value {
            v.string = value
            v.setSelectedRange(NSRange(location:(value as NSString).length,length:0))
            v.scrollRangeToVisible(v.selectedRange())
            mentions.refreshColor(in:v)
            let handler = context.coordinator
            DispatchQueue.main.async { [weak v,weak handler] in if let v { handler?.resize(v) } }
        }
        // Focus is observed for drawing only. SwiftUI can update between
        // resignFirstResponder and its deferred binding write.
    }
    static func dismantleNSView(_ scroll:NSScrollView,coordinator:Coordinator) {
        if let v = scroll.documentView as? AssistantTextView {
            v.delegate = nil;v.send = nil;v.focusChanged = nil;v.pasteScript = nil;v.mentions = nil
        }
    }
}

struct AssistantCommandStyle:ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration:Configuration)->some View {
        Row(label:configuration.label,pressed:configuration.isPressed,enabled:enabled)
    }
    private struct Row<Label:View>:View {
        let label:Label
        let pressed:Bool
        let enabled:Bool
        @State var hover = false
        var body:some View {
            label.padding(.horizontal,9).frame(minHeight:37)
                .background(Theme.ink.opacity(!enabled ? 0 : pressed ? 0.13 : hover ? 0.075 : 0),in:RoundedRectangle(cornerRadius:6))
                .contentShape(Rectangle()).onHover { hover = $0 }
                .opacity(enabled ? 1:0.5)
                .animation(WorkspaceMotion.control(hover),value:hover)
        }
    }
}
