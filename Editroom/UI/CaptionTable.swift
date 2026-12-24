import AppKit
import SwiftUI
import Combine

/// Use the same font, wrapping and content width for measurement and editing.
private enum CaptionMetrics {
    static let font = NSFont.systemFont(ofSize:WorkspaceTokens.TypeSize.support)
    static let line = WorkspaceTokens.TypeSize.supportLine
    static let inset = WorkspaceTokens.Space.item
    static let target = WorkspaceTokens.Space.group
    static let paragraph:NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = line
        p.maximumLineHeight = line
        p.lineBreakMode = .byWordWrapping
        p.lineBreakStrategy = [.pushOut,.standard]
        return p
    }()
    static func clock(_ long:Bool) -> CGFloat { long ? 58 : 36 }
    static func textWidth(_ width:CGFloat,clock:CGFloat) -> CGFloat {
        max(44,width-inset-clock-WorkspaceTokens.Space.pair-target)
    }
    static func height(_ string:String,width:CGFloat) -> CGFloat {
        let size = (string as NSString).boundingRect(with:CGSize(width:width,height:10000),
            options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:font,.paragraphStyle:paragraph])
        return max(line,ceil(size.height))+2*inset
    }
}

enum CaptionTime {
    static func label(_ time:Double,duration:Double) -> String {
        let n = max(0,Int(time.rounded(.down)))
        if duration >= 3600 { return String(format:"%02d:%02d:%02d",n/3600,n/60%60,n%60) }
        return String(format:"%02d:%02d",n/60,n%60)
    }
    static func caret(_ text:String,utf16:Int) -> Int {
        var offset = 0, result = 0
        for c in text {
            offset += String(c).utf16.count
            if offset > utf16 { break }
            result += 1
        }
        return result
    }
}

@MainActor final class CaptionReading:ObservableObject {
    @Published var browsing = false
    @Published var editing:String?
    @Published var follows = UserDefaults.standard.object(forKey:"captionFollowPlayback") as? Bool ?? true {
        didSet {
            if !CommandLine.arguments.contains("--selftest") { UserDefaults.standard.set(follows,forKey:"captionFollowPlayback") }
        }
    }
    @Published var center = UserDefaults.standard.bool(forKey:"captionCenterFollow") {
        didSet { if !CommandLine.arguments.contains("--selftest") { UserDefaults.standard.set(center,forKey:"captionCenterFollow") } }
    }
    var jump:((String,Bool)->Void)?
    var resume:(()->Void)?
}

final class CaptionNativeText:NSTextView {
    var focus:((CaptionNativeText)->Void)?
    var blur:((CaptionNativeText)->Void)?
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { focus?(self) }
        return ok
    }
    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { blur?(self) }
        return ok
    }
    var accept:((Int)->Void)?
    var escape:(()->Void)?
    var history:((Bool)->Bool)?
    var activeEnd = 0
    private var pivot:Int?
    override func keyDown(with event:NSEvent) {
        if hasMarkedText() { super.keyDown(with:event); return }
        if [36,76].contains(event.keyCode) {
            let selection = selectedRange()
            let offset = selection.length == 0 ? selection.location : activeEnd
            accept?(CaptionTime.caret(string,utf16:offset))
            return
        }
        if event.keyCode == 53 { escape?();return }
        super.keyDown(with:event)
    }
    override func performKeyEquivalent(with event:NSEvent) -> Bool {
        if !hasMarkedText(), event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z",
           history?(event.modifierFlags.contains(.shift)) == true { return true }
        return super.performKeyEquivalent(with:event)
    }
    override func setSelectedRange(_ point:NSRange,affinity:NSSelectionAffinity,stillSelecting flag:Bool) {
        if point.length == 0 { pivot = point.location; activeEnd = point.location }
        else { activeEnd = pivot == NSMaxRange(point) ? point.location : NSMaxRange(point) }
        super.setSelectedRange(point,affinity:affinity,stillSelecting:flag)
    }
    override func paste(_ sender:Any?) {
        if let value = NSPasteboard.general.string(forType:.string) {
            let parts = value.components(separatedBy:.newlines).filter { !$0.isEmpty }
            insertText(CaptionText.join(parts),replacementRange:selectedRange())
        } else { super.pasteAsPlainText(sender) }
    }
}

final class CaptionNativeCell:NSView {
    let text = CaptionNativeText()
    let time = NSButton()
    let status = NSButton()
    var reviewAction:(()->Void)?
    var seek:(()->Void)?
    var selected = false
    var current = false
    var focused = false
    var hovered = false
    var hasSourceUpdate = false
    var rowID = ""
    var timeWidth = CaptionMetrics.clock(false)
    var tracker:NSTrackingArea?
    override var isFlipped:Bool { true }
    override init(frame:NSRect) {
        super.init(frame:frame)
        text.isRichText = false
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        text.font = CaptionMetrics.font
        text.drawsBackground = false
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.widthTracksTextView = true
        text.isHorizontallyResizable = false
        text.isVerticallyResizable = true
        text.maxSize = CGSize(width:1e6,height:1e6)
        text.defaultParagraphStyle = CaptionMetrics.paragraph
        time.isBordered = false; time.alignment = .left
        time.font = NSFont.monospacedDigitSystemFont(ofSize:WorkspaceTokens.TypeSize.micro,weight:.regular)
        time.target = self; time.action = #selector(jump)
        status.isBordered = false; status.imagePosition = .imageOnly; status.title = ""
        status.target = self; status.action = #selector(compare)
        addSubview(time); addSubview(text);addSubview(status)
    }
    required init?(coder:NSCoder) { fatalError() }
    @objc func compare() { reviewAction?() }
    @objc func jump() { seek?() }
    override func updateTrackingAreas() {
        if let tracker { removeTrackingArea(tracker) }
        tracker = NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeInKeyWindow,.inVisibleRect],owner:self,userInfo:nil)
        addTrackingArea(tracker!)
        super.updateTrackingAreas()
    }
    override func mouseEntered(with event:NSEvent) { hovered = true;needsDisplay = true }
    override func mouseExited(with event:NSEvent) { hovered = false;needsDisplay = true }
    override func layout() {
        super.layout()
        let inset = CaptionMetrics.inset, target = CaptionMetrics.target
        // During a live resize AppKit may lay out the cell before it shrinks
        // the column. Keep the right-hand action within the actual viewport.
        let width = visibleRect.isEmpty ? bounds.width : min(bounds.width,visibleRect.maxX)
        let top = floor(inset+(CaptionMetrics.line-target)/2)
        time.frame = NSRect(x:inset,y:top,width:timeWidth,height:target)
        text.frame = NSRect(x:inset+timeWidth+WorkspaceTokens.Space.pair,y:inset,
                            width:CaptionMetrics.textWidth(width,clock:timeWidth),
                            height:max(CaptionMetrics.line,bounds.height-2*inset))
        status.frame = NSRect(x:width-target,y:top,width:target,height:target)
    }
    override func draw(_ dirtyRect:NSRect) {
        let inside = bounds.insetBy(dx:0.5,dy:1.5)
        let path = NSBezierPath(roundedRect:inside,xRadius:6,yRadius:6)
        if current || selected || hovered {
            Theme.NS.ink.withAlphaComponent(current ? 0.075 : selected ? 0.055 : 0.04).setFill()
            path.fill()
        } else {
            Theme.NS.stroke.setFill();NSRect(x:5,y:bounds.height-1,width:max(1,bounds.width-10),height:0.5).fill()
        }
        if selected || focused {
            Theme.NS.ink.withAlphaComponent(focused ? 0.9 : 0.55).setStroke()
            path.lineWidth = 1; path.stroke()
        }
        if current {
            Theme.NS.accent.setFill()
            NSBezierPath(roundedRect:NSRect(x:0,y:8,width:3,height:bounds.height-16),xRadius:1.5,yRadius:1.5).fill()
        }
    }
}

/// The play clock publishes directly into a reused table. A frame change does not
/// invalidate a SwiftUI hierarchy of thousands of text editors.
struct CaptionTable:NSViewRepresentable {
    @ObservedObject var model:EditorModel
    let rows:[CaptionBlock]
    @ObservedObject var reading:CaptionReading
    let filtering:Bool
    var sourceID:UUID? = nil

    func makeCoordinator() -> Coordinator { Coordinator(model,reading,sourceID:sourceID) }
    func makeNSView(context:Context) -> NSScrollView { context.coordinator.makeScroll() }
    func updateNSView(_ view:NSScrollView,context:Context) { context.coordinator.apply(rows,filtering:filtering) }
    static func dismantleNSView(_ view:NSScrollView,coordinator:Coordinator) { coordinator.finish() }

    final class Scroll:NSScrollView {
        var manual:(()->Void)?
        var resized:(()->Void)?
        var mounted:(()->Void)?
        private var width:CGFloat = 0
        private var laidOut = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { mounted?() }
        }
        override func scrollWheel(with event:NSEvent) {
            if abs(event.scrollingDeltaY)>0.01 { manual?() }
            super.scrollWheel(with:event)
        }
        override func layout() {
            super.layout()
            let ready = contentSize.width > 100 && contentSize.height > 12
            if abs(width-contentSize.width) > 0.5 || (ready && !laidOut) {
                width = contentSize.width
                laidOut = ready
                DispatchQueue.main.async { [weak self] in self?.resized?() }
            }
        }
    }

    @MainActor final class Coordinator:NSObject,NSTableViewDelegate,NSTableViewDataSource,NSTextViewDelegate {
        let model:EditorModel
        let reading:CaptionReading
        private let table = NSTableView()
        private weak var scroll:Scroll?
        private var observations:Set<AnyCancellable> = []
        private var records:[CaptionBlock] = []
        private var index:[String:Int] = [:]
        private var playing:String?
        private var focusBlock:CaptionBlock?
        private weak var editor:CaptionNativeText?
        private var queuedFocus:(String,Int)?
        private var previousSplit:(String,Int,String)?
        private var filtering = false
        private var followLater = false
        private var long = false
        private var readOnly = false
        private var applying = false
        private var requested:String?
        private var heights:[String:CGFloat] = [:]
        private var styleKey = ""
        private var poolRevision:Int?
        private var manualObserved:NSObjectProtocol?
        private var temporary:(String,CaptionBlock,Bool)?
        private var bodyWidth:CGFloat { CaptionMetrics.textWidth(table.bounds.width,clock:CaptionMetrics.clock(long)) }
        let sourceID:UUID?
        private var duration:Double { model.project.asset(sourceID)?.duration ?? model.project.duration }
        private var locked:Bool { sourceID == nil && model.captionReadOnly }
        private func select(_ ids:Set<String>) {
            if sourceID != nil { model.sourceCaptionSelection = ids }
            else { model.selectCaptions(ids) }
        }
        init(_ model:EditorModel,_ reading:CaptionReading,sourceID:UUID? = nil) {
            self.model = model;self.reading = reading;self.sourceID = sourceID
        }
        func makeScroll() -> NSScrollView {
            let v = Scroll()
            v.hasVerticalScroller = true; v.hasHorizontalScroller = false
            v.drawsBackground = false; v.borderType = .noBorder
            table.headerView = nil;table.style = .plain
            table.intercellSpacing = .zero
            table.autoresizingMask = [.width]
            table.backgroundColor = .clear
            table.selectionHighlightStyle = .none
            table.usesAlternatingRowBackgroundColors = false
            table.usesAutomaticRowHeights = false
            table.allowsMultipleSelection = true
            table.allowsEmptySelection = true
            table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
            let col = NSTableColumn(identifier:.init("caption"))
            col.minWidth = 100;col.width = col.minWidth;col.resizingMask = .autoresizingMask
            table.addTableColumn(col)
            table.dataSource = self;table.delegate = self
            table.setAccessibilityLabel(ui("字幕列表","Caption list"))
            v.documentView = table;scroll = v
            v.manual = { [weak self] in self?.userScroll() }
            v.resized = { [weak self] in self?.resize() }
            v.mounted = { [weak self] in self?.scheduleRequestedEdit() }
            manualObserved = NotificationCenter.default.addObserver(forName:NSScrollView.willStartLiveScrollNotification,object:v,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated { self?.userScroll() }
            }
            if let sourceID {
                model.browser.$range.sink { [weak self] range in
                    guard let self,self.model.browser.target?.id == sourceID else { return }
                    let moved = self.model.browser.range.cursor != range.cursor
                    if moved && self.reading.browsing && self.reading.follows {
                        DispatchQueue.main.async { [weak self] in self?.follow() }
                    }
                    self.tick(0,sourceTime:range.time)
                }.store(in:&observations)
            } else {
                model.clock.$frame.sink { [weak self] f in self?.tick(f) }.store(in:&observations)
                model.captionLocate.sink { [weak self] in self?.follow() }.store(in:&observations)
            }
            reading.jump = { [weak self] id, edit in self?.open(id,edit:edit) }
            reading.resume = { [weak self] in self?.follow() }
            return v
        }
        func finish() {
            if let manualObserved { NotificationCenter.default.removeObserver(manualObserved) }
            observations.removeAll()
            if let editor, !editor.hasMarkedText() { finishTyping(editor) }
            reading.jump = nil; reading.resume = nil
        }
        func userScroll() {
            guard reading.follows,!reading.browsing else { return }
            reading.browsing = true
            scroll?.contentView.layer?.removeAllAnimations()
        }
        func follow() {
            guard reading.follows else { return }
            if reading.browsing { reading.browsing = false }
            tick(model.clock.frame,force:true)
        }
        func resize() {
            guard !records.isEmpty else { return }
            heights.removeAll()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                table.noteHeightOfRows(withIndexesChanged:IndexSet(integersIn:records.indices))
            }
            // A newly mounted inspector initially measures long transcripts at
            // the minimum column width. After the final width arrives the
            // focused cue may have moved by thousands of pixels. Its ID,
            // not the old scroll offset or playback time, owns this reveal.
            if let edit = focusBlock, let row = index[edit.id], !reading.browsing {
                reveal(row,center:true)
                refresh()
            } else { tick(model.clock.frame,force:true) }
            scheduleRequestedEdit()
        }
        func apply(_ incoming:[CaptionBlock], filtering:Bool) {
            var rows = incoming
            if let temp = temporary, let position = rows.firstIndex(where:{$0.id == temp.1.id}) {
                var draft = rows[position]
                draft.cueKey = temp.0
                draft.words[0].text = ""
                draft.words = [draft.words[0]]
                rows.insert(draft,at:position+(temp.2 ? 0 : 1))
            }
            let isLong = duration >= 3600
            let theme = "\(Theme.current)-\(UIStrings.english)-\(model.cutStamp.revision)-\(model.captionRecognitionActive)"
            let update = rows != records || readOnly != locked || isLong != long || theme != styleKey || poolRevision != model.cutStamp.poolRevision
            poolRevision = model.cutStamp.poolRevision
            long = isLong; styleKey = theme; readOnly = locked
            let completingSearch = self.filtering && !filtering
            self.filtering = filtering
            if update {
                let saved = scroll?.contentView.bounds.origin
                let former = records
                applying = true
                records = rows; index = [:]
                for (i,b) in rows.enumerated() { index[b.id] = i }
                if let edit = focusBlock, index[edit.id] == nil {
                    editor?.delegate = nil
                    editor = nil; focusBlock = nil
                    DispatchQueue.main.async { [weak self] in self?.reading.editing = nil }
                }
                heights.removeAll()
                if former.map(\.id) == rows.map(\.id), focusBlock != nil {
                    let changed = IndexSet(rows.indices.filter{ rows[$0] != former[$0] && rows[$0].id != focusBlock?.id })
                    if !changed.isEmpty {
                        table.reloadData(forRowIndexes:changed,columnIndexes:IndexSet(integer:0))
                        table.noteHeightOfRows(withIndexesChanged:changed)
                    }
                } else {
                    table.reloadData()
                    if let saved, !filtering { scroll?.contentView.scroll(to:NSPoint(x:0,y:min(saved.y,max(0,table.bounds.height-(scroll?.contentSize.height ?? 0))))) }
                }
                applying = false
                tick(model.clock.frame,force:former.isEmpty || completingSearch)
            } else if completingSearch { tick(model.clock.frame,force:true) }
            scheduleRequestedEdit()
            if let (id,caret) = queuedFocus, index[id] != nil {
                queuedFocus = nil
                DispatchQueue.main.async { [weak self] in self?.open(id,edit:true,caret:caret) }
            }
            refresh()
        }
        // The transcript pencil can switch both the inspector and the track.
        // SwiftUI may update rows before the table has a window for keyboard focus.
        private func scheduleRequestedEdit() {
            guard let id = model.captionEditRequest, requested != id, index[id] != nil,
                  scroll?.window != nil else { return }
            requested = id
            DispatchQueue.main.async { [weak self] in
                guard let self, self.requested == id else { return }
                self.requested = nil
                guard self.model.captionEditRequest == id, self.table.window != nil,
                      self.index[id] != nil else { return }
                self.scroll?.layoutSubtreeIfNeeded()
                guard let size = self.scroll?.contentSize, size.width > 100, size.height > 12 else { return }
                self.open(id,edit:true)
                if self.model.captionEditRequest == id { self.model.captionEditRequest = nil }
            }
        }
        func numberOfRows(in tableView:NSTableView) -> Int { records.count }
        func tableView(_ tableView:NSTableView,heightOfRow row:Int) -> CGFloat {
            guard records.indices.contains(row) else { return WorkspaceTokens.Space.row }
            let b = records[row]
            if let h = heights[b.id] { return h }
            let string = (b.id == focusBlock?.id ? editor?.string : nil) ?? b.text
            let h = CaptionMetrics.height(string,width:bodyWidth)
            heights[b.id] = h
            return h
        }
        private func cell(_ row:Int,make:Bool = false) -> CaptionNativeCell? {
            guard row >= 0, row < table.numberOfRows else { return nil }
            return table.view(atColumn:0,row:row,makeIfNecessary:make) as? CaptionNativeCell
        }
        func tableView(_ tableView:NSTableView,viewFor column:NSTableColumn?,row:Int) -> NSView? {
            guard records.indices.contains(row) else { return nil }
            let key = NSUserInterfaceItemIdentifier("caption.row")
            let v = table.makeView(withIdentifier:key,owner:self) as? CaptionNativeCell ?? CaptionNativeCell(frame:.zero)
            v.identifier = key
            let b = records[row]
            v.rowID = b.id;v.timeWidth = CaptionMetrics.clock(long)
            v.time.title = CaptionTime.label(b.start,duration:duration)
            v.time.toolTip = String(format:"%.3f – %.3f  ·  %.2f s",b.start,b.end,b.end-b.start)
            v.time.contentTintColor = Theme.NS.textDim
            v.text.focus = { [weak self] view in self?.begin(view) }
            v.text.blur = { [weak self] view in self?.finishTyping(view) }
            v.text.delegate = self;v.text.textColor = Theme.NS.text
            v.text.insertionPointColor = Theme.NS.text
            v.text.isEditable = !readOnly
            v.text.isSelectable = true
            if v.text !== editor || v.text.window?.firstResponder !== v.text { v.text.string = b.text }
            v.text.setAccessibilityLabel(ui("字幕 ","Caption ")+v.time.title)
            v.seek = { [weak self] in self?.open(b.id,edit:false) }
            v.status.image = nil; v.status.toolTip = nil
            v.status.isEnabled = !readOnly && b.review == "conflict"
            v.status.isHidden = !readOnly && b.review == nil && !b.estimated
            v.reviewAction = { [weak self] in
                guard b.review == "conflict", let key = b.cueKey else { return }
                self?.open(b.id,edit:false)
                self?.model.inspectedCaptionDifference = b.clipID.uuidString + "/" + key
            }
            if readOnly || b.review != nil || b.estimated {
                let icon = readOnly ? "lock" : b.review == "changed-source" || b.review == "edited-source" ? "arrow.triangle.2.circlepath" : "exclamationmark.circle"
                v.status.image = NSImage(systemSymbolName:icon,accessibilityDescription:readOnly ? ui("已锁定","Locked") : ui("待复核","Needs review"))
                v.status.contentTintColor = v.status.isEnabled ? Theme.NS.text : Theme.NS.textDim
                v.status.toolTip = b.reviewDescription
            }
            v.hasSourceUpdate = false
            v.toolTip = nil;v.text.toolTip = nil
            v.status.menu = nil
            if let item = model.captionReview(b,source:sourceID) {
                v.hasSourceUpdate = true
                v.toolTip = item.tip; v.text.toolTip = item.tip
                v.status.isEnabled = !item.locked && !model.captionRecognitionActive
                v.status.isHidden = false
                v.status.image = NSImage(systemSymbolName:item.locked ? "lock" : "smallcircle.filled.circle.fill",
                                        accessibilityDescription:item.tip)
                v.status.contentTintColor = Theme.NS.review
                v.status.toolTip = item.tip
                v.reviewAction = { [weak self] in
                    guard let self else { return }
                    self.table.window?.makeFirstResponder(self.table)
                    self.model.finishReview(item)
                }
                let menu = NSMenu()
                menu.addItem(ActionItem(ui("忽略此更改","Ignore This Change")) { [weak self] in self?.model.finishReview(item,accept:false) })
                v.status.menu = menu
            }
            v.status.image = v.status.image?.withSymbolConfiguration(.init(pointSize:WorkspaceTokens.TypeSize.micro,weight:.medium))
            decorate(v)
            return v
        }
        func decorate(_ view:CaptionNativeCell) {
            view.current = playing == view.rowID
            view.selected = (sourceID == nil ? model.captionSelection : model.sourceCaptionSelection).contains(view.rowID)
            view.focused = focusBlock?.id == view.rowID
            view.needsDisplay = true
        }
        func refresh() {
            let visible = table.rows(in:table.visibleRect)
            guard visible.location != NSNotFound else { return }
            for row in visible.location..<NSMaxRange(visible) { if let v = cell(row) { decorate(v) } }
        }
        func tableViewSelectionDidChange(_ notification:Notification) {
            guard !applying else { return }
            let selected = table.selectedRowIndexes.compactMap { records.indices.contains($0) ? records[$0].id : nil }
            if !selected.isEmpty {
                select(Set(selected))
                if NSApp.currentEvent?.type == .keyDown { userScroll() }
                refresh()
            }
        }
        func tick(_ frame:Int,force:Bool = false,sourceTime:Double? = nil) {
            let t:Double
            if let sourceID { t = model.browser.target?.id == sourceID ? sourceTime ?? model.browser.range.time : -1 }
            else { t = Double(frame)/model.project.fps }
            var l = 0, r = records.count
            while l < r {
                let mid = (l+r)/2
                if records[mid].end <= t { l = mid+1 } else { r = mid }
            }
            let next = records.indices.contains(l) && records[l].start <= t+0.000001 ? records[l].id : nil
            let old = playing
            guard old != next || force else { return }
            playing = next
            for id in [old,next].compactMap({$0}) {
                if let row = index[id],let v = cell(row) { decorate(v) }
            }
            guard reading.follows, next != nil, !reading.browsing else { return }
            guard focusBlock == nil, !filtering else { followLater = true;return }
            reveal(l,center:reading.center,animate:!force && (sourceID == nil ? model.isPlaying : model.browser.playing))
        }
        func reveal(_ row:Int,center:Bool,animate:Bool = false) {
            guard let scroll, row >= 0, row < table.numberOfRows else { return }
            table.layoutSubtreeIfNeeded()
            let clip = scroll.contentView, visible = clip.bounds, item = table.rect(ofRow:row)
            var y = visible.minY
            if center { y = item.midY-visible.height/2 }
            else if item.minY < visible.minY || item.height > visible.height { y = item.minY }
            else if item.maxY > visible.maxY { y = item.maxY-visible.height }
            y = max(0,min(y,table.bounds.height-visible.height))
            if abs(y-visible.minY) < 0.5 { return }
            let point = CGPoint(x:0,y:y)
            clip.layer?.removeAllAnimations()
            if animate && !WorkspaceMotion.immediate && abs(y-visible.minY) < visible.height {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = WorkspaceMotion.followDuration; ctx.timingFunction = CAMediaTimingFunction(name:.easeInEaseOut)
                    clip.animator().setBoundsOrigin(point)
                }
            } else { clip.scroll(to:point) }
            scroll.reflectScrolledClipView(clip)
        }
        func open(_ id:String,edit:Bool,caret:Int? = nil) {
            guard let i = index[id] else { return }
            let b = records[i]
            if let sourceID {
                model.seekSourceCaption(sourceID,at:b.start,until:b.end)
            } else if !edit {
                model.focusArea(.timeline)
                model.seek(to:b.start)
            }
            select([id])
            reveal(i,center:edit || reading.center)
            if edit && !readOnly, let v = cell(i,make:true)?.text {
                table.window?.makeFirstResponder(v)
                begin(v)
                v.setSelectedRange(NSRange(location:min((v.string as NSString).length,caret ?? 0),length:0))
            }
            refresh()
        }
        func textDidBeginEditing(_ notification:Notification) {
            if let v = notification.object as? CaptionNativeText { begin(v) }
        }
        func begin(_ v:CaptionNativeText) {
            guard !readOnly,let cell = v.superview as? CaptionNativeCell,let i = index[cell.rowID], records.indices.contains(i) else { return }
            let b = records[i]
            if focusBlock?.id == b.id && editor === v { return }
            focusBlock = b;editor = v
            reading.editing = b.id
            select([b.id])
            v.accept = { [weak self,weak v] caret in
                if let v { self?.enter(v,caret:caret) }
            }
            v.escape = { [weak self,weak v] in
                guard let self,let v else { return }
                v.string = b.text
                self.finishTyping(v,save:false)
                v.window?.makeFirstResponder(self.table)
            }
            v.history = { [weak self,weak v] redo in
                guard let self,let v, v.string == b.text,let previous = self.previousSplit else { return false }
                let matches = redo ? b.id == previous.0 : b.id == previous.2
                guard matches else { return false }
                self.finishTyping(v,save:false)
                if redo { self.model.redo() } else { self.model.undo() }
                self.queuedFocus = redo ? (previous.2,0) : (previous.0,previous.1)
                return true
            }
            refresh()
        }
        func textDidChange(_ notification:Notification) {
            guard let v = notification.object as? CaptionNativeText,let id = focusBlock?.id,let i = index[id] else { return }
            if !v.hasMarkedText() {
                heights[id] = nil
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0
                    table.noteHeightOfRows(withIndexesChanged:IndexSet(integer:i))
                }
            }
        }
        func textDidEndEditing(_ notification:Notification) {
            guard let v = notification.object as? CaptionNativeText, v === editor else { return }
            finishTyping(v)
        }
        func finishTyping(_ v:CaptionNativeText,save:Bool = true) {
            guard let b = focusBlock, v === editor else { return }
            let new = v.string
            editor = nil;focusBlock = nil
            v.accept = nil;v.escape = nil;v.history = nil
            let draft = temporary
            temporary = nil
            if save && !applying && !readOnly {
                if let draft, draft.0 == b.cueKey {
                    _ = model.insertBlankCaption(beside:draft.1,before:draft.2,value:new,source:sourceID)
                } else if let sourceID {
                    if b.text != new { model.updateSourceCaptions(sourceID,rows:[b]) { $0.setCaptionText(b,to:new) } }
                } else if b.text != new, model.captionBlocks.contains(where:{$0.id == b.id && $0.text == b.text}) {
                    model.setCaptionText(b,to:new)
                }
            }
            reading.editing = nil
            if let draft, draft.0 == b.cueKey {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.temporary == nil, self.index[b.id] != nil else { return }
                    self.apply(self.records.filter { $0.id != b.id },filtering:self.filtering)
                }
            }
            if followLater { followLater = false; tick(model.clock.frame,force:true) }
            refresh()
        }
        func enter(_ v:CaptionNativeText,caret:Int) {
            guard !v.hasMarkedText(), !readOnly, let b = focusBlock else { return }
            let text = v.string
            if temporary != nil {
                finishTyping(v)
                v.window?.makeFirstResponder(table)
                return
            }
            if caret <= 0 || caret >= text.count {
                finishTyping(v)
                let key = "draft-\(UUID().uuidString)"
                temporary = (key,b,caret <= 0)
                var blank = b
                blank.cueKey = key
                queuedFocus = (blank.id,0)
                reading.editing = blank.id
                // The representable can be skipped when the model has not changed.
                // Publish the provisional row to AppKit now, before focusing it.
                apply(records,filtering:filtering)
                return
            }
            let anchor = v.selectedRange().location
            let next:String?
            if let sourceID { next = model.splitSourceCaption(sourceID,block:b,value:text,caret:caret) }
            else { next = model.splitCaption(b,value:text,caret:caret) }
            guard let target = next else { return }
            finishTyping(v,save:false)
            previousSplit = (b.id,anchor,target)
            queuedFocus = (target,0)
            reading.editing = target
        }
    }
}

extension CaptionBlock {
    var reviewDescription:String {
        switch review {
        case "mix":return ui("多路声音重叠，请听审","Overlapping sources. Check audio.")
        case "conflict":return ui("新识别与原校对冲突","Recognition differs from prior edit.")
        case "changed-source","edited-source":return ui("原声已改，请核对译文","Source changed. Review translation.")
        case "orphan":return ui("找不到对应原句","Source line missing.")
        case "fast":return ui("语速较快","Fast speech")
        case "width":return ui("检查文字宽度","Check text width")
        default:return estimated ? ui("词内分条，显示时间为估算","Display timing estimated") : ui("已锁定","Locked")
        }
    }
}
