import SwiftUI
import AppKit

enum ContentDropHint: Equatable {
    case place(String)
    case blocked
}

/// Only the floating clip observes pointer movement. The editor, WebKit selection
/// and timeline layout must stay put as the pointer crosses the panel boundary.
@MainActor final class ContentDragFeedback: ObservableObject {
    struct ClipPreview {
        let text: String
        let duration: String
        let video: Bool
        var picture: CGImage?
        var point: NSPoint
        var destination: ContentDropHint?

        var subtitle: String {
            switch destination {
            case .place(let title): return title
            case .blocked: return ui("此处无法放置","Can’t drop here")
            case nil: return duration
            }
        }
        var canDrop: Bool {
            if case .place = destination { return true }
            return false
        }
    }
    @Published var clip: ClipPreview?
}

struct ContentDragPreview: View {
    @ObservedObject var feedback: ContentDragFeedback

    var body: some View {
        GeometryReader { geo in
            if let clip = feedback.clip {
                HStack(spacing: 9) {
                    Group {
                        if let image = clip.picture {
                            Image(decorative: image, scale: 1).resizable().scaledToFill()
                        } else {
                            Image(systemName: clip.video ? "film" : "waveform").foregroundStyle(Theme.chip)
                        }
                    }
                    .frame(width: 54, height: 32)
                    .background(Theme.bg)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(clip.text).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text)
                        Text(clip.subtitle).font(.system(size: 11)).monospacedDigit()
                            .foregroundStyle(Theme.chip)
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(8).frame(width: 234, height: 48)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(clip.canDrop ? Theme.accent : Theme.stroke))
                .shadow(color: .black.opacity(0.23), radius: 6, y: 3)
                // The workspace shares the window's bottom edge. Keep the playhead,
                // clip edges and the actual drop point clear of the floating preview.
                .position(x: min(geo.size.width - 123, max(123, clip.point.x + 131)),
                          y: min(geo.size.height - 30, max(30, geo.size.height - clip.point.y - 45)))
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The card body, a cart row and the whole cart share one drag source. Never put the
/// transcript, media paths or time mapping on the system pasteboard.
struct ContentDragHandle: NSViewRepresentable {
    let model: EditorModel
    enum Origin: Equatable {
        case selection(ContentSelection)
        case row(UUID)
        case shelf
        case agent(UUID)
        case delivery(UUID,UUID)

        var message: UUID? { if case .delivery(let message,_) = self { return message }; return nil }
        var isAgent: Bool { if case .agent = self { return true }; return message != nil }

        @MainActor func items(in model: EditorModel) -> [ContentShelfItem] {
            switch self {
            case .selection(let quote): return [model.contentItem(quote)]
            case .row(let id): return model.contentShelf.filter { $0.id == id }
            case .shelf: return model.contentShelf
            case .agent(let id): return model.interview.board?.rows.filter { $0.id == id }.map(\.item) ?? []
            case .delivery(let message,let id):
                return model.interview.delivery(for:message)?.rows.filter { $0.id == id }.map(\.item) ?? []
            }
        }
    }
    let origin: Origin
    var actions: [String: CGRect] = [:]
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {
        view.model = model
        view.origin = origin
        if origin == .shelf { model.contentSession.floating.trigger = view }
        if case .agent(let id) = origin {
            model.interview.pointer.rowViews.setObject(view,forKey:id as NSUUID)
        }
        view.actions = actions
    }

    final class Handle: NSView {
        private struct Press {
            let source: EditorModel
            let point: NSPoint
            let origin: Origin
            let items: [ContentShelfItem]
            let order: [UUID]
            let stamp: CutStamp
            let frame: (asset: UUID, time: Double)?
        }

        weak var model: EditorModel?
        var origin: Origin?
        private var parts: Result<[ContentEdit.Part],Error>?
        private var usableShelf:[ContentShelfItem]?
        private var previewFrame: (asset:UUID,time:Double)?
        private var edgeScroll: Task<Void,Never>?
        private var edgeEvent: NSEvent?
        var actions: [String: CGRect] = [:] {
            didSet { if actions != oldValue { window?.invalidateCursorRects(for: self) } }
        }
        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        private var press: Press?
        private weak var canvas: TimelineCanvas?
        private var lifted = false
        private var pushedCursor = false
        var isTracking: Bool { press != nil }
        private var reorderList: NSView? {
            if origin?.message != nil { return nil }
            return origin?.isAgent == true ? model?.interview.pointer.list : model?.contentSession.floating.list
        }

        private func isButton(_ p: NSPoint) -> Bool { actions.values.contains { $0.contains(p) } }

        // Let the real SwiftUI buttons own clicks, accessibility and drag-out
        // cancellation. The card never synthesizes a click on mouse up.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard !isButton(convert(point, from: superview)) else { return nil }
            return super.hitTest(point)
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
            for button in actions.values { addCursorRect(button, cursor: .arrow) }
        }

        override func mouseDown(with event: NSEvent) {
            guard let window, let model, let origin, let target = model.timelineCanvas, target.window === window,
                  !isButton(convert(event.locationInWindow, from: nil)) else { return }
            if isTracking { finish(nil) }
            window.makeFirstResponder(self)
            canvas = target
            let items = origin.items(in:model)
            // The empty shelf still has a click action. Only dragging it
            // requires an item, which mouseDragged checks separately.
            guard origin == .shelf || !items.isEmpty else { return }
            let order = origin.isAgent ? (model.interview.delivery(for:origin.message)?.rows.map(\.id) ?? []) : model.contentShelf.map(\.id)
            let frame = items.first.flatMap { firstFrame($0.selection, model.originalTimeline(for:$0) ?? model.project) }
            if let frame { _ = model.media.thumbnail(asset: frame.asset, time: frame.time) }
            press = Press(source:model,point:event.locationInWindow,origin:origin,items:items,
                          order:order,stamp:model.cutStamp,frame:frame)
            NotificationCenter.default.addObserver(self, selector: #selector(cancelOperation(_:)),
                                                   name: NSWindow.didResignKeyNotification, object: window)
        }

        private func valid(_ press: Press, _ target: TimelineCanvas) -> Bool {
            guard let model, model === press.source, origin == press.origin,
                  window != nil, target.window === window, model.timelineCanvas === target,
                  model.cutStamp == press.stamp else { return false }
            if press.origin.isAgent {
                return model.agentPanelOpen && !model.interview.busy &&
                    model.interview.delivery(for:press.origin.message)?.rows.map(\.id) == press.order &&
                    press.origin.items(in:model) == press.items
            }
            guard model.inspectorSection == .content, !model.agentPanelOpen else { return false }
            switch press.origin {
            case .agent,.delivery: return false
            case .selection(let s): return model.contentSession.selection == s
            case .shelf: return model.contentShelf == press.items
            case .row:
                return model.contentSession.shelfOpen && model.contentShelf.map(\.id) == press.order &&
                    press.origin.items(in:model) == press.items
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let press, let first = press.items.first else { return }
            guard let canvas, valid(press, canvas) else { finish(nil); return }
            let p = event.locationInWindow
            let feedback = press.source.contentSession.dragFeedback
            if !lifted {
                guard hypot(press.point.x - p.x, press.point.y - p.y) >= 4 else { return }
                lifted = true
                if window?.isKeyWindow == true { NSCursor.closedHand.push(); pushedCursor = true }
            }
            let floating = press.source.contentSession.floating
            let boundary = insertion(for:press,event:event)
            trackEdge(boundary == nil ? nil : event)
            if press.origin.isAgent {
                let pointer = press.source.interview.pointer
                if pointer.insertion != boundary { pointer.insertion = boundary }
            } else if floating.insertion != boundary { floating.insertion = boundary }
            if boundary == nil && parts == nil {
                parts = Result {
                    if press.origin.isAgent {
                        return try press.source.interview.manualParts(press.items.map(\.id),owner:press.origin.message,on:press.source)
                    }
                    if press.origin == .shelf {
                        let rows = press.source.readPassages(press.items)
                        let ready = rows.filter(\.available)
                        guard !ready.isEmpty else {
                            throw MCPToolError(ui("购物车里的选段暂时不可用，请检查来源。","No available passages. Check the sources in the cart."))
                        }
                        usableShelf = ready.map(\.item)
                        return ready.compactMap(\.part)
                    }
                    return try press.source.contentParts(press.items)
                }
                if case .success(let resolved) = parts, let first = resolved.first {
                    previewFrame = firstFrame(first.selection,first.source ?? press.source.project)
                    if let frame = previewFrame { _ = press.source.media.thumbnail(asset:frame.asset,time:frame.time) }
                }
            }
            let chosen = usableShelf ?? press.items
            let count = chosen.count
            let quote = (try? parts?.get().first?.selection.text) ?? first.selection.text
            let title = count < press.items.count
                ? ui("仅加入可用的 \(count)/\(press.items.count) 段","Add \(count)/\(press.items.count) available clips")
                : (count > 1 ? ui("\(count) 段 · ","\(count) passages · ") : "") + quote
            let duration = chosen.reduce(0) { $0 + $1.selection.length }
            var clip = feedback.clip ?? .init(text: String(title.prefix(80)),
                                               duration: String(format: ui("%.1f 秒","%.1f s"), duration),
                                               video: press.frame != nil, point: p)
            if let frame = previewFrame ?? press.frame {
                clip.picture = press.source.media.cachedThumbnail(asset: frame.asset, time: frame.time)
            }
            clip.point = p
            clip.destination = canvas.contentDrag(press.items, parts:parts, from:press.source, event:event, commit:false,agent:press.origin.isAgent)
            if let boundary {
                clip.destination = .place(boundary == press.order.count ? ui("移到最后","Move to end") :
                                            ui("移到第 \(boundary + 1) 段前","Move before passage \(boundary + 1)"))
            }
            feedback.clip = clip
        }

        private func insertion(for press:Press,event:NSEvent) -> Int? {
            if press.origin.isAgent {
                guard press.origin.message == nil,event.window === window else { return nil }
                return press.source.interview.pointer.boundary(press.order,point:event.locationInWindow,in:window)
            }
            guard case .row = press.origin, let list = press.source.contentSession.floating.list,
                  list.window === window, event.window === window else { return nil }
            let point = list.convert(event.locationInWindow, from:nil)
            guard list.visibleRect.insetBy(dx:-3,dy:-5).contains(point), list.bounds.height > 0 else { return nil }
            let y = list.isFlipped ? point.y : list.bounds.height - point.y
            return max(0,min(press.order.count,Int((y * CGFloat(press.order.count) / list.bounds.height).rounded())))
        }

        // Reordering a long list should work without a second hand on a scroll
        // wheel. Keep tracking a stationary pointer near the visible edges.
        private func trackEdge(_ event: NSEvent?) {
            edgeEvent = event
            guard let event, let list = reorderList,
                  edgeStep(event,list) != 0 else {
                edgeScroll?.cancel()
                edgeScroll = nil
                return
            }
            guard edgeScroll == nil else { return }
            edgeScroll = Task { [weak self,weak list] in
                try? await Task.sleep(for:.milliseconds(150))
                while !Task.isCancelled, let self, let event = self.edgeEvent, let list {
                    let step = self.edgeStep(event,list)
                    let next = list.visibleRect.offsetBy(dx:0,dy:step).intersection(list.bounds)
                    guard step != 0, !next.isEmpty, list.scrollToVisible(next) else {
                        self.edgeScroll = nil
                        return
                    }
                    self.mouseDragged(with:event)
                    try? await Task.sleep(for:.milliseconds(20))
                }
            }
        }

        private func edgeStep(_ event:NSEvent,_ list:NSView) -> CGFloat {
            let visible = list.visibleRect
            guard visible.height < list.bounds.height else { return 0 }
            let p = list.convert(event.locationInWindow,from:nil)
            if p.y - visible.minY < 20, visible.minY > 0 { return -8 }
            if visible.maxY - p.y < 20, visible.maxY < list.bounds.maxY { return 8 }
            return 0
        }

        // Ask the existing filmstrip cache for the selected frame, never a
        // different shot from the file's poster. No decoding in mouseDragged.
        private func firstFrame(_ quote: ContentSelection, _ project: Project) -> (asset: UUID, time: Double)? {
            if let id = quote.assetID {
                return project.asset(id)?.kind == .video ? (id, quote.start) : nil
            }
            for track in project.videoTracks.reversed() where !track.hidden {
                if let clip = project.clips.first(where: {
                    $0.trackID == track.id && $0.start <= quote.start && quote.start < $0.end && $0.kind == .video
                }), let id = clip.assetID { return (id, clip.sourceTime(at: quote.start)) }
            }
            return nil
        }

        private func finish(_ event: NSEvent?) {
            guard let press else { return }
            trackEdge(nil)
            let target = canvas
            self.press = nil
            canvas = nil
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
            if pushedCursor { NSCursor.pop(); pushedCursor = false }
            let session = press.source.contentSession
            defer { parts = nil; previewFrame = nil; usableShelf = nil }
            guard lifted else {
                if case .agent(let id) = press.origin, let event, let target, valid(press,target),
                   event.window === window, bounds.contains(convert(event.locationInWindow,from:nil)) {
                    press.source.interview.pointer.toggle(id)
                }
                if press.origin == .shelf, let event, let target, valid(press,target),
                   event.window === window, bounds.contains(convert(event.locationInWindow,from:nil)) {
                    session.shelfOpen.toggle()
                }
                return
            }
            lifted = false
            session.dragFeedback.clip = nil
            if press.origin.isAgent { press.source.interview.pointer.insertion = nil }
            else { session.floating.insertion = nil }
            guard let target else { return }
            let release = valid(press, target) ? event : nil
            if let release, case .row(let id) = press.origin, let boundary = insertion(for:press,event:release) {
                target.contentDrag(press.items, parts:nil, from:press.source, event:nil, commit:false)
                press.source.moveContentItem(id,before:boundary)
                return
            }
            if let release, case .agent(let id) = press.origin, let boundary = insertion(for:press,event:release) {
                target.contentDrag(press.items, parts:nil, from:press.source, event:nil, commit:false)
                press.source.interview.movePick(id,before:boundary,on:press.source)
                return
            }
            let chosen = usableShelf ?? press.items
            let result = target.contentDrag(chosen, parts:parts, from:press.source, event:release, commit:release != nil,
                                            agent:press.origin.isAgent,delivery:press.origin.message)
            if press.origin == .shelf, release != nil {
                if result == .blocked { session.shelfOpen = true }
                else if chosen.count < press.items.count, press.stamp != press.source.cutStamp {
                    let n = press.items.count - chosen.count
                    session.message = ui("已加入 \(chosen.count) 段，\(n) 段不可用，仍保留在购物车。",
                                         "Added \(chosen.count) clips. \(n) unavailable clips remain in the cart.")
                }
            }
        }

        override func mouseUp(with event: NSEvent) { finish(event) }
        override func cancelOperation(_ sender: Any?) { finish(nil) }
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window { finish(nil) }
            super.viewWillMove(toWindow: newWindow)
        }
    }
}
