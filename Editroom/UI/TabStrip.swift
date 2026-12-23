import SwiftUI
import AppKit

/// The current library’s open timelines, as tabs across the title bar, each as wide as its name (up to a limit), with + for a
/// new one. Only the tab in front has a pill; the others are just their names until hovered. With more than
/// fit, they shrink evenly and their names are cut short. Each timeline keeps its film icon.
struct TabStrip: View {
    @ObservedObject var workspace: Workspace
    @State private var frames: [String: CGRect] = [:]
    @State private var drag: TabDrag?

    /// Narrower than this, tabs are put in the "more tabs" menu instead.
    static let minTab: CGFloat = 108
    private static let spacing: CGFloat = 2
    private static let plusWidth: CGFloat = 26
    private static let moreWidth: CGFloat = 100
    private static let compactMore: CGFloat = 26

    /// A narrow title bar must not put an invisible close button on top of
    /// the assistant or export controls. Keep the active tab and its pointer.
    static func capacity(count:Int,width:CGFloat) -> (limit:Int,more:CGFloat,minimum:CGFloat) {
        let per = minTab + spacing
        let overflow = count > 1 && CGFloat(count)*per + plusWidth > width
        let menu = overflow ? (width >= moreWidth+4+per+plusWidth ? moreWidth : compactMore) : 0
        let room = max(0,width - plusWidth - menu - (overflow ? 4 : 0))
        let limit = overflow ? max(1,Int(room/per)) : count
        return (limit,menu,min(minTab,max(0,room-spacing)))
    }

    var body: some View {
        GeometryReader { g in
            let tabs = workspace.tabs
            let sizing = Self.capacity(count:tabs.count,width:g.size.width)
            let (shown, hidden) = split(tabs, limit:sizing.limit)
            HStack(spacing: 4) {
                if !hidden.isEmpty {
                    MoreTabsButton(hidden:hidden,compact:sizing.more == Self.compactMore) { workspace.select($0) }
                        .frame(width:sizing.more)
                }
                TabRow(minTab:sizing.minimum,spacing:Self.spacing) {
                    ForEach(shown, id: \.slot) { model in
                        let moving = drag?.source == model.slot
                        TabItem(workspace: workspace, model: model, active: model.slot == workspace.active.book.current.slot, single: tabs.count == 1,
                                compact:sizing.minimum < Self.minTab, moving: moving, reorder: reorder(model),
                                select: { workspace.select(model) },
                                close: { workspace.close(model) },
                                closeOthers: tabs.count > 1 ? { workspace.closeOthers(than: model) } : nil)
                            .offset(x: drag?.offsets[model.slot] ?? 0)
                            .animation(moving || drag == nil ? nil : WorkspaceMotion.control(), value: drag?.target)
                            // Measure the original slots, outside the moving content.
                            .background {
                                GeometryReader { geo in
                                    Color.clear.preference(key: TabFrames.self,
                                                           value: [model.slot: geo.frame(in: .named("tabRow"))])
                                }
                            }
                            .zIndex(moving ? 1 : 0)
                    }
                    NewTabButton { workspace.newTab() }
                }
                .coordinateSpace(name: "tabRow")
                .onPreferenceChange(TabFrames.self) { frames = $0 }
            }
        }
        .frame(height: 28)
        .clipped()
        .contentShape(Rectangle())
    }

    private func reorder(_ model: LibraryBook.Timeline) -> (CGFloat, Bool) -> Void {
        { dx, ended in
            let drop = TabDrag(source: model.slot, dx: dx, frames: frames)
            drag = ended ? nil : drop
            if ended, let drop { workspace.moveTab(model, toSlot: drop.target) }
        }
    }

    private struct TabFrames: PreferenceKey {
        static let defaultValue: [String: CGRect] = [:]
        static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
            value.merge(nextValue()) { _, new in new }
        }
    }

    /// Preview the gap as the dragged edge crosses each neighbor's midpoint. Keep the
    /// layout and project order unchanged until release, even when tab widths differ.
    struct TabDrag {
        let source: String
        let target: String
        private(set) var offsets: [String: CGFloat] = [:]

        init?(source: String, dx: CGFloat, frames: [String: CGRect]) {
            guard frames.count > 1, let start = frames[source] else { return nil }
            self.source = source
            let bounds = frames.values.reduce(CGRect.null) { $0.union($1) }
            let shift = min(bounds.maxX - start.maxX, max(bounds.minX - start.minX, dx))
            offsets[source] = shift
            let gap = start.width + TabStrip.spacing
            var destination = source
            var furthest: CGFloat = 0
            for (slot, frame) in frames {
                let distance = shift > 0 ? frame.midX - start.maxX : start.minX - frame.midX
                guard distance > 0, distance < abs(shift) else { continue }
                offsets[slot] = shift > 0 ? -gap : gap
                if distance > furthest {
                    destination = slot
                    furthest = distance
                }
            }
            target = destination
        }
    }

    /// The tabs that fit, keeping the one in front, and the rest for the menu.
    private func split(_ tabs: [LibraryBook.Timeline],limit fit:Int) -> ([LibraryBook.Timeline], [LibraryBook.Timeline]) {
        guard tabs.count <= fit else {
            let front = tabs.firstIndex { $0.slot == workspace.active.book.current.slot } ?? 0
            // The last ones show, unless the one in front is further left: then the run ending at it.
            var from = max(0, tabs.count - fit)
            if front < from { from = max(0, front - fit + 1) }
            let shown = Array(tabs[from..<min(tabs.count, from + fit)])
            return (shown, tabs.filter { t in !shown.contains { $0.slot == t.slot } })
        }
        return (tabs, [])
    }
}

/// "6 more tabs ⌄": the tabs that don't fit, to pick from.
private struct MoreTabsButton: View {
    let hidden: [LibraryBook.Timeline]
    let compact:Bool
    private var label:String {
        ui("另有 \(hidden.count) 条",hidden.count == 1 ? "1 more tab" : "\(hidden.count) more tabs")
    }
    let pick: (LibraryBook.Timeline) -> Void
    @State private var hovering = false

    var body: some View {
        Button {
            let menu = NSMenu()
            for model in hidden {
                let item = NSMenuItem(title: model.title, action: #selector(MenuAction.run), keyEquivalent: "")
                item.image = NSImage(systemSymbolName: "film", accessibilityDescription: nil)
                let action = MenuAction { pick(model) }
                item.target = action
                item.representedObject = action
                menu.addItem(item)
            }
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        } label: {
            HStack(spacing: 5) {
                if !compact {
                    Text(label).font(.system(size: WorkspaceTokens.TypeSize.support,weight:.medium))
                        .lineLimit(1).truncationMode(.tail)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(hovering ? Theme.text : Theme.textDim)
            .padding(.horizontal,compact ? 0 : 7)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(Capsule().fill(Theme.ink.opacity(hovering ? 0.08 : 0.04)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(ui("切换其他时间线","Show other timelines")+" · "+label)
        .onHover { hovering = $0 }
    }
}

/// A menu item's action, as a closure.
private final class MenuAction: NSObject {
    let body: () -> Void
    init(_ body: @escaping () -> Void) { self.body = body }
    @objc func run() { body() }
}

/// Lays tabs out from the left, each as wide as it would like up to a limit, with the last view (+) after them.
/// Short of room, the widest give way first, down to an equal share each.
private struct TabRow: Layout {
    var maxTab: CGFloat = 190
    var minTab: CGFloat
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = widths(subviews, available: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? w.reduce(0, +) + spacing * CGFloat(max(0, w.count - 1)), height: proposal.height ?? 28)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (view, w) in zip(subviews, widths(subviews, available: bounds.width)) {
            view.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: w, height: bounds.height))
            x += w + spacing
        }
    }

    private func widths(_ subviews: Subviews, available: CGFloat) -> [CGFloat] {
        guard let plus = subviews.last?.sizeThatFits(.unspecified).width else { return [] }
        let ideals = subviews.dropLast().map { min(maxTab, $0.sizeThatFits(.unspecified).width) }
        var room = available - plus - spacing * CGFloat(subviews.count - 1)
        var out = ideals
        // The narrowest keep their size; the rest share what's left.
        var left = ideals.indices.sorted { ideals[$0] < ideals[$1] }
        while let i = left.first {
            let share = room / CGFloat(left.count)
            if ideals[i] <= share {
                room -= ideals[i]
                left.removeFirst()
            } else {
                for j in left { out[j] = max(minTab, share) }
                break
            }
        }
        return out + [plus]
    }
}

private struct TabItem: View {
    let workspace: Workspace
    let model: LibraryBook.Timeline
    let active: Bool
    let single: Bool
    let compact:Bool
    let moving: Bool
    let reorder: (CGFloat, Bool) -> Void
    let select: () -> Void
    let close: () -> Void
    let closeOthers: (() -> Void)?
    @State private var hovering = false

    @State private var editing = false

    @ViewBuilder var body: some View {
        if editing {
            ToolbarNameField(name: model.title, label: ui("时间线名称","Timeline name")) { [editor = workspace.active] value in
                editing = false
                if let value { editor.renameTimeline(model.slot, to: value) }
            }
            .frame(minWidth:compact ? 0 : TabStrip.minTab, idealWidth: 164, maxWidth: .infinity)
        } else {
            tab
        }
    }

    @ViewBuilder private var tab: some View {
        // The only tab shows × on hover (closing its project), unless it's already empty.
        let closable = !single || !workspace.active.isBlank
        let showsClose = closable && (single ? hovering : active || hovering)
        HStack(spacing: 0) {
            // Start drags on the label, leaving the close button its own mouse tracking.
            HStack(spacing: 6) {
                Image(systemName: "film")
                    .font(.system(size: WorkspaceTokens.TypeSize.support, weight: .medium))
                    .foregroundStyle(active ? Theme.text : Theme.textDim)
                    .accessibilityHidden(true)
                Text(model.title)
                    .font(.system(size: WorkspaceTokens.TypeSize.control, weight: .medium))
                    .foregroundStyle(active ? Theme.text : Theme.textDim)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if active && workspace.active.showsUnsaved {
                    Circle().fill(active ? Theme.textDim : Theme.textFaint).frame(width: 5, height: 5)
                }
            }
            .padding(.leading,compact ? 5 : 13)
            .padding(.trailing,compact ? 3 : (closable ? 6 : 13))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .overlay(TabPointer(select: select, rename: rename, reorder: reorder))
            if closable {
                // Room for × kept on every tab, so a tab doesn't change width as it's hovered.
                TabCloseButton(action: close)
                    .opacity(showsClose ? 1 : 0)
                    .allowsHitTesting(showsClose)
                    .padding(.trailing,compact ? 3 : 6)
            }
        }
        .background(Capsule().fill(fill))
        .contentShape(Capsule())
        .onHover { hovering = $0 }
        .help(ui("\(model.title) · 双击重命名","\(model.title) · Double-click to rename"))
        .contextMenu {
            Button(ui("重命名时间线…","Rename Timeline…")) { rename() }
            Button(ui("关闭时间线","Close Timeline"), action: close)
            if let closeOthers { Button(ui("关闭其他时间线","Close Other Timelines"), action: closeOthers) }
        }
        .animation(WorkspaceMotion.control(hovering), value: hovering)
    }

    private func rename() {
        editing = true
    }

    private var fill: Color {
        if single { return .clear }
        if moving { return Theme.raised }
        if active { return Theme.ink.opacity(0.13) }
        return hovering ? Theme.ink.opacity(0.06) : .clear
    }
}

private struct TabCloseButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(hovering ? Theme.text : Theme.textDim)
                .frame(width: 16, height: 16)
                .background(Circle().fill(Theme.ink.opacity(hovering ? 0.12 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(ui("关闭时间线","Close Tab")+" (\(ShortcutStore.shared.combos(.closeTab).first?.display ?? "⌘W"))")
    }
}

private struct NewTabButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: WorkspaceTokens.TypeSize.support, weight: .medium))
                .foregroundStyle(hovering ? Theme.text : Theme.textDim)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Theme.ink.opacity(hovering ? 0.08 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(ui("在当前项目新建时间线","Add a timeline to this project"))
    }
}

/// Use the native click count in the title bar. One recognizer owns both presses
/// and only starts a reorder once the pointer leaves the click tolerance.
private struct TabPointer: NSViewRepresentable {
    let select: () -> Void
    let rename: () -> Void
    let reorder: (CGFloat, Bool) -> Void
    func makeNSView(context: Context) -> Pointer { Pointer() }
    func updateNSView(_ view: Pointer, context: Context) { view.actions = self }

    final class Pointer: NSView {
        var actions: TabPointer?
        private var down: CGFloat?
        private var moving = false
        private var twice = false
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? {
            if NSApp.currentEvent?.type == .rightMouseDown { return nil }
            return super.hitTest(point)
        }
        override func mouseDown(with event: NSEvent) {
            // A custom tab pointer does not resign the title bar field editor by default.
            if let field = window?.firstResponder as? NSTextView, field.isFieldEditor {
                window?.makeFirstResponder(nil)
            }
            down = event.locationInWindow.x
            moving = false
            twice = event.clickCount == 2
        }
        override func mouseDragged(with event: NSEvent) {
            guard let down else { return }
            let dx = event.locationInWindow.x - down
            if abs(dx) > 4 { moving = true }
            if moving { actions?.reorder(dx, false) }
        }
        override func mouseUp(with event: NSEvent) {
            guard let down else { return }
            self.down = nil
            if moving { actions?.reorder(event.locationInWindow.x - down, true) }
            else if bounds.contains(convert(event.locationInWindow, from: nil)) {
                if twice { actions?.rename() } else { actions?.select() }
            }
        }
    }
}
