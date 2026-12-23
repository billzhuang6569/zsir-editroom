import AppKit
import SwiftUI
import WebKit

/// WebKit reports the actual line in viewport coordinates. The two native
/// controls move with that line without affecting the width or height of the text.
struct ContentSelectionTools: View {
    let model: EditorModel
    @ObservedObject var floating: ContentFloatingState
    @State private var hover: String?

    var body: some View {
        GeometryReader { geo in
            // The clip card can change the viewport in the very same layout
            // pass as a new selection. WebKit may coalesce that resize event.
            Color.clear.allowsHitTesting(false).task(id:geo.size) {
                await Task.yield()
                guard !Task.isCancelled else { return }
                _ = try? await model.contentSession.webView?.evaluateJavaScript("window.contentEditor?.reportAnchor()")
            }
            if let r = floating.anchor, r.maxY > 0, r.minY < geo.size.height {
                let x = min(geo.size.width - 46,max(46,r.midX))
                let y = r.minY - 23
                HStack(spacing: 2) {
                    tool("pencil", ui("修改对应字幕","Edit matching caption")) { model.editContentCaption() }
                    Rectangle().fill(Theme.ink.opacity(0.16)).frame(width:1,height:15)
                    tool("cart.badge.plus", ui("悬挂选段","Save to passage cart")) { model.shelveContent() }
                }
                .padding(3)
                .background(Theme.raised,in:RoundedRectangle(cornerRadius:9))
                .overlay(RoundedRectangle(cornerRadius:9).stroke(Theme.ink.opacity(0.18)).allowsHitTesting(false))
                .shadow(color:.black.opacity(0.24),radius:6,y:3)
                .position(x:x,y:y >= 17 ? y : min(geo.size.height-18,r.maxY+23))
            }
        }
    }

    private func tool(_ name:String,_ label:String,_ action:@escaping ()->Void) -> some View {
        Button(action:action) {
            Image(systemName:name).font(.system(size:15,weight:.medium))
                .foregroundStyle(hover == name ? Theme.accent : Theme.text)
                .frame(width:33,height:28)
                .background(hover == name ? Theme.hover : .clear,in:RoundedRectangle(cornerRadius:6))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
            .onHover { hover = $0 ? name : nil }
    }
}

struct ContentShelfButton: View {
    let model: EditorModel
    let count: Int
    let open: Bool
    @State private var hover = false

    var body: some View {
        let label = ui("悬挂选段（\(count)）","Passage cart (\(count))")
        Image(systemName:open ? "cart.fill" : "cart").font(.system(size:14,weight:.medium))
            .foregroundStyle(open ? Theme.accent : Theme.chip)
            .offset(x:count > 0 ? -3 : 0,y:count > 0 ? 1 : 0)
            .frame(width:32,height:28)
            .background(open || hover ? Theme.button : .clear,in:RoundedRectangle(cornerRadius:6))
            .overlay(alignment:.topTrailing) {
                if count > 0 {
                    Text(count > 99 ? "99+" : "\(count)").font(.system(size:9,weight:.bold)).monospacedDigit()
                        .foregroundStyle(Theme.text).padding(.horizontal,3).frame(minWidth:14,minHeight:14)
                        .background(Theme.raised,in:Capsule())
                        .overlay(Capsule().stroke(Theme.accent,lineWidth:1.2))
                        .offset(x:1,y:-2).allowsHitTesting(false)
                }
            }
            .overlay { ContentDragHandle(model:model,origin:.shelf) }
            .help(count == 0 ? label : ui("点击查看悬挂选段，拖到时间线加入全部 \(count) 段",
                                         "Click to view saved passages. Drag to add all \(count) to the timeline."))
            .onHover { hover = $0 }
            .accessibilityElement(children:.ignore).accessibilityLabel(label)
            .accessibilityAddTraits(.isButton).accessibilityAction { model.contentSession.shelfOpen.toggle() }
    }
}

/// Keep the cart in the inspector window. A separate NSPopover would interrupt
/// native mouse tracking on the way from a row to the timeline.
struct ContentShelfPanel: View {
    let model: EditorModel
    let items: [ContentShelfItem]
    @ObservedObject var floating: ContentFloatingState
    @State private var hover: UUID?
    @State private var readings: [UUID:EditorModel.ShelfReading] = [:]
    @State private var removal: (before:[ContentShelfItem],after:[ContentShelfItem])?
    private var unavailable:Set<UUID> { Set(readings.values.filter { !$0.available }.map { $0.item.id }) }

    private func refresh() {
        readings = Dictionary(model.readPassages(items).map { ($0.item.id,$0) },uniquingKeysWith:{ a,_ in a })
    }

    private func remove(_ ids:Set<UUID>) {
        let rest = items.filter { !ids.contains($0.id) }
        removal = (items,rest)
        model.setContentShelf(rest)
    }

    private let rowHeight: CGFloat = 38

    var body: some View {
        GeometryReader { geo in
            VStack(alignment:.leading,spacing:0) {
                HStack(spacing:7) {
                    Text(ui("悬挂选段","Saved passages")).font(.system(size:13,weight:.semibold))
                    if !items.isEmpty {
                        let length = items.reduce(0) { $0 + $1.selection.length }
                        Text(String(format:ui("%d 段 · %.1f 秒","%d · %.1f s"),items.count,length))
                            .font(.system(size:11)).monospacedDigit().foregroundStyle(Theme.textDim)
                    }
                    Spacer(minLength:0)
                    if let removal,removal.after == items {
                        Button(ui("撤销移除","Undo removal")) {
                            guard model.contentShelf == removal.after else { return }
                            model.setContentShelf(removal.before)
                            self.removal = nil
                        }.buttonStyle(.plain).foregroundStyle(Theme.chip).font(.system(size:11))
                            .background(MagicAnchor(key:"shelf.undo"))
                    } else if !items.isEmpty {
                        Button(ui("清空","Clear")) { remove(Set(items.map(\.id))) }
                            .buttonStyle(.plain).foregroundStyle(Theme.textDim).font(.system(size:11))
                            .help(ui("清空购物车，保留时间线上的片段","Empty the cart without changing the timeline"))
                            .background(MagicAnchor(key:"shelf.clear"))
                    }
                    close(ui("收起悬挂选段","Close saved passages")) { model.contentSession.shelfOpen = false }
                }.padding(.leading,13).padding(.trailing,7).frame(height:38)
                Rectangle().fill(Theme.stroke).frame(height:1)
                if items.isEmpty {
                    HStack(spacing:8) {
                        Image(systemName:"cart.badge.plus").font(.system(size:16))
                        Text(ui("选中文字后，点上方的购物车就能存到这里。","Select text and click the cart above it to save a passage."))
                            .font(.system(size:12)).fixedSize(horizontal:false,vertical:true)
                    }.foregroundStyle(Theme.chip).padding(14)
                } else {
                    ScrollView {
                        VStack(spacing:0) {
                            ForEach(Array(items.enumerated()),id:\.element.id) { index,item in
                                row(item,index)
                            }
                        }
                        .background(ShelfBounds(floating:floating))
                        .overlay(alignment:.top) {
                            if let index = floating.insertion {
                                Rectangle().fill(Theme.accent).frame(height:2)
                                    .offset(y:min(CGFloat(items.count)*rowHeight-2,max(0,CGFloat(index)*rowHeight-1)))
                                    .allowsHitTesting(false)
                            }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height:min(CGFloat(items.count)*rowHeight, max(rowHeight,min(266,geo.size.height-94))))
                    .padding(.vertical,5).padding(.horizontal,5)
                    Rectangle().fill(Theme.stroke).frame(height:1)
                    HStack(spacing:7) {
                        if unavailable.isEmpty {
                            Label(ui("选段随项目保存，可反复拖入时间线","Saved with the project. Drag to the timeline again anytime."),systemImage:"hand.draw")
                                .foregroundStyle(Theme.textDim)
                        } else {
                            let n = max(0,items.count-unavailable.count)
                            Text(n == 0 ? ui("请检查标记的来源","Check the marked sources") :
                                    ui("拖购物车只加入可用的 \(n) 段","Dragging the cart adds \(n) available clips"))
                                .foregroundStyle(Theme.textDim)
                            Spacer(minLength:0)
                            Button(ui("移除不可用项","Remove unavailable")) { remove(unavailable) }
                                .buttonStyle(.plain).foregroundStyle(Theme.chip).fixedSize()
                                .background(MagicAnchor(key:"shelf.unavailable"))
                        }
                    }.font(.system(size:11)).fixedSize(horizontal:false,vertical:true)
                        .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,12).padding(.vertical,9)
                }
            }
            .foregroundStyle(Theme.text)
            .background(Theme.raised,in:RoundedRectangle(cornerRadius:12))
            .overlay(RoundedRectangle(cornerRadius:12).stroke(Theme.ink.opacity(0.16)).allowsHitTesting(false))
            .background(ShelfDismissArea(session:model.contentSession))
            .onAppear { refresh() }
            .onChange(of:items) { _,_ in refresh() }
            .onChange(of:model.contentSession.ticket) { _,_ in refresh() }
            .shadow(color:.black.opacity(0.28),radius:12,y:5)
            .frame(width:min(360,geo.size.width))
            .frame(maxWidth:.infinity,alignment:.trailing)
        }
    }

    private func row(_ item:ContentShelfItem,_ index:Int) -> some View {
        let reading = readings[item.id]
        let quote = reading?.quote ?? item.selection
        let reason = reading?.reason
        return HStack(spacing:2) {
            HStack(spacing:8) {
                Image(systemName:reason == nil ? "circle.grid.2x2.fill" : "exclamationmark.circle")
                    .font(.system(size:11)).foregroundStyle(reason == nil ? Theme.textDim : Theme.review)
                VStack(alignment:.leading,spacing:1) {
                    Text(quote.text.isEmpty ? ui("未命名选段","Untitled passage") : quote.text)
                        .font(.system(size:13,weight:.medium)).lineLimit(1).truncationMode(.tail)
                    if let reason {
                        Text(reason).font(.system(size:11)).lineLimit(1).foregroundStyle(Theme.textDim)
                    }
                }
                Spacer(minLength:0)
                Text(reason == nil ? String(format:ui("%.1f 秒","%.1f s"),quote.length) : ui("不可用","Unavailable"))
                    .font(.system(size:11)).monospacedDigit().foregroundStyle(reason == nil ? Theme.textDim : Theme.review).fixedSize()
            }
            .padding(.leading,9).frame(maxHeight:.infinity)
            .overlay { ContentDragHandle(model:model,origin:.row(item.id)) }
            .help(reason ?? quote.text)
            .accessibilityElement(children:.combine)
            .accessibilityAction(named:ui("上移","Move up")) { model.moveContentItem(item.id,before:index-1) }
            .accessibilityAction(named:ui("下移","Move down")) { model.moveContentItem(item.id,before:index+2) }
            .accessibilityAction(named:ui("追加","Append")) { model.insertContent([item],at:model.project.duration) }
            close(ui("移除这段","Remove passage")) { remove([item.id]) }
        }
        .frame(height:rowHeight)
        .background(hover == item.id ? Theme.hover : .clear,in:RoundedRectangle(cornerRadius:7))
        .onHover { hover = $0 ? item.id : nil }
    }

    private func close(_ label:String,_ action:@escaping ()->Void) -> some View {
        Button(action:action) {
            Image(systemName:"xmark").font(.system(size:11,weight:.medium)).foregroundStyle(Theme.chip)
                .frame(width:26,height:26).contentShape(Rectangle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}

private struct ShelfBounds: NSViewRepresentable {
    let floating: ContentFloatingState
    func makeNSView(context:Context) -> NSView { NSView() }
    func updateNSView(_ view:NSView,context:Context) { floating.list = view }
}

private struct ShelfDismissArea: NSViewRepresentable {
    let session: ContentSession
    func makeNSView(context:Context) -> Area { Area() }
    func updateNSView(_ view:Area,context:Context) { view.session = session }
    final class Area: NSView {
        weak var session: ContentSession?
        private var monitor: Any?
        override func hitTest(_ point:NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching:.leftMouseDown) { [weak self] event in
                guard let self, let session = self.session else { return event }
                let trigger = session.floating.trigger
                if event.window !== self.window ||
                    (!self.convert(self.bounds,to:nil).contains(event.locationInWindow) &&
                     trigger.map { $0.convert($0.bounds,to:nil).contains(event.locationInWindow) } != true) {
                    session.shelfOpen = false
                }
                return event
            }
        }
    }
}
