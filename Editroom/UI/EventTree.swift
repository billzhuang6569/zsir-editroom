import SwiftUI
import UniformTypeIdentifiers

/// Events are project metadata. No drag or menu action in this tree touches a disk folder.
struct EventSplit<Content: View>: View {
    @ObservedObject var model: EditorModel
    @ViewBuilder let content: () -> Content
    @AppStorage("events.width") private var width = 144.0
    @AppStorage("events.height") private var height = 144.0

    var body: some View {
        GeometryReader { frame in
            if frame.size.width >= 360 {
                HStack(spacing: 0) {
                    EventTree(model:model, stacked:false)
                        .frame(width: min(max(120, width),frame.size.width - 206))
                    Splitter(vertical:true) { x in
                        width = min(max(120,x-frame.frame(in:.global).minX),frame.size.width - 206)
                    }.zIndex(2)
                    content()
                }
            } else {
                let limit = max(80,frame.size.height - 94)
                VStack(spacing: 0) {
                    EventTree(model:model, stacked:true)
                        .frame(height:model.eventExpanded ? min(max(90,height),limit) : 32)
                    Splitter(vertical:false) { y in
                        height = min(max(90,y-frame.frame(in:.global).minY),limit)
                        model.eventExpanded = true
                    }.zIndex(2)
                    content()
                }
            }
        }
    }
}

struct EventMoveMenu: View {
    @ObservedObject var model:EditorModel
    let ids:Set<UUID>
    var body: some View {
        Menu(ui("移至事件","Move to Event")) {
            Button(ui("未分类","Unassigned")) { model.assignEvent(ids,to:nil) }
            ForEach(model.book.events, id:\.id) { e in
                Button(e.name) { model.assignEvent(ids,to:e.id) }
                    .disabled(ids.isSubset(of:e.members))
            }
            Divider()
            Button(ui("用所选素材新建事件…","New Event with Selection…")) {
                if let name = LibraryPrompt.name(ui("新建事件","New Event"),value:"") {
                    model.saveEvent(name, members:ids)
                }
            }
        }
    }
}

private struct EventTree: View {
    @ObservedObject var model:EditorModel
    let stacked: Bool
    @FocusState private var focused: Bool
    @State private var editing: UUID?
    @State private var hovering:EventFilter?
    @State private var targeted:EventFilter?
    @State private var endTarget = false
    private var positions: [EventFilter] { [.all, .unassigned] + model.book.events.map { .event($0.id) } }

    private func choose(_ filter:EventFilter) {
        focused = true
        if model.eventFilter != filter { model.filterEvent(filter) }
        else { model.focusArea(.events) }
    }
    private func move(_ step:Int) -> KeyPress.Result {
        guard editing == nil, model.editorArea == .events else { return .ignored }
        let items = positions
        let old = items.firstIndex(of:model.eventFilter) ?? 0
        model.eventExpanded = true
        choose(items[min(items.count-1,max(0,old+step))])
        return .handled
    }
    private func remove(_ e:LibraryBook.Event) {
        let alert = EditroomAlert()
        alert.messageText = ui("删除事件「\(e.name)」？","Delete “\(e.name)”?")
        alert.informativeText = ui("其中的 \(e.members.count) 项将回到未分类。磁盘文件和时间线保持原样。",
                                   "\(e.members.count) items will return to Unassigned. Files and timelines will stay intact.")
        alert.addButton(withTitle:ui("删除事件","Delete Event")).hasDestructiveAction = true
        alert.addButton(withTitle:ui("取消","Cancel"))
        if alert.runModal() == .alertFirstButtonReturn { model.removeEvent(e.id) }
    }
    private func drop(_ providers:[NSItemProvider], into filter:EventFilter?) -> Bool {
        guard filter != .all, let p = providers.first(where:{ $0.canLoadObject(ofClass:NSString.self) }) else { return false }
        let stamp = model.cutStamp
        _ = p.loadObject(ofClass:NSString.self) { value, _ in
            guard let token = value as? String else { return }
            Task { @MainActor in
                guard stamp == model.cutStamp else { return }
                if let data = model.eventDrag, data.token == token, data.stamp == stamp {
                    model.eventDrag = nil
                    if case .event(let id) = filter { model.reorderEvent(data.id,before:id) }
                    else if filter == nil { model.reorderEvent(data.id,before:nil) }
                } else if let drag = model.browser.frozen, drag.token == token, drag.stamp == stamp {
                    model.browser.frozen = nil
                    if case .event(let id) = filter { model.assignEvent(Set(drag.ids),to:id) }
                    else if filter == .unassigned { model.assignEvent(Set(drag.ids),to:nil) }
                }
            }
        }
        return true
    }
    private func row(_ filter:EventFilter, _ name:String, _ icon:String, _ count:Int) -> some View {
        let current = model.eventFilter == filter
        let target = targeted == filter
        return HStack(spacing:6) {
            Image(systemName:icon).font(.system(size:12,weight:.medium)).frame(width:15)
                .foregroundStyle(current || target ? Theme.text : Theme.textDim)
                .overlay { if icon == "folder.fill" { Image(systemName:"star.fill").font(.system(size:7)).foregroundStyle(Theme.panel).offset(y:0.5) } }
            Text(name).font(.system(size: WorkspaceTokens.TypeSize.support,weight:current ? .semibold : .regular))
                .lineLimit(1).truncationMode(.tail).frame(maxWidth:.infinity,alignment:.leading)
            if target, let drag = model.browser.frozen {
                Text("+\(drag.ids.count)").foregroundStyle(Theme.text).monospacedDigit()
            } else { Text("\(count)").foregroundStyle(Theme.textDim).monospacedDigit() }
        }
        .font(.system(size: WorkspaceTokens.TypeSize.micro)).foregroundStyle(current ? Theme.text : Theme.textDim)
        .padding(.horizontal,7).frame(height:27).contentShape(Rectangle())
        .background(current ? Theme.ink.opacity(0.115) : hovering == filter || target ? Theme.hover : .clear,in:RoundedRectangle(cornerRadius:5))
        .overlay(RoundedRectangle(cornerRadius:5).strokeBorder(target ? Theme.accent : .clear,lineWidth:1.5))
        .onHover { over in if over { hovering = filter } else if hovering == filter { hovering = nil } }
        .onTapGesture {
            choose(filter)
            if NSApp.currentEvent?.clickCount == 2, case .event(let id) = filter { editing = id }
        }
        .help(name).accessibilityAddTraits(current ? [.isSelected,.isButton] : .isButton)
        .onDrop(of:[.plainText],isTargeted:Binding(get:{ target },set:{ on in
            if on, filter != .all { targeted = filter }
            else if targeted == filter { targeted = nil }
        })) { drop($0,into:filter) }
    }
    @ViewBuilder private func item(_ event: LibraryBook.Event) -> some View {
        if editing == event.id {
            ToolbarNameField(name:event.name,label:ui("事件名称","Event Name")) { name in
                editing = nil
                if let name { model.saveEvent(name,id:event.id) }
                focused = true
            }.frame(height:27)
        } else {
            row(.event(event.id),event.name,"folder.fill",event.members.count)
                .onDrag {
                    let token = "editroom-event:" + UUID().uuidString
                    model.browser.frozen = nil
                    model.eventDrag = (token,event.id,model.cutStamp)
                    return NSItemProvider(object:token as NSString)
                }
                .contextMenu {
                    Button(ui("重命名","Rename")) { editing = event.id }
                    if let i = model.book.events.firstIndex(where:{$0.id == event.id}) {
                        Button(ui("上移","Move Up")) {
                            if i > 0 { model.reorderEvent(event.id,before:model.book.events[i-1].id) }
                        }.disabled(i == 0)
                        Button(ui("下移","Move Down")) {
                            model.reorderEvent(event.id,before:model.book.events.dropFirst(i+2).first?.id)
                        }.disabled(i+1 == model.book.events.count)
                    }
                    Divider()
                    Button(ui("删除事件…","Delete Event…")) { remove(event) }
                }
        }
    }
    private func create(_ selection:Bool) {
        if let name = LibraryPrompt.name(ui("新建事件","New Event"),value:"") {
            model.saveEvent(name,includeSelection:selection)
        }
    }
    private var add: some View {
        Button { create(false) } label: {
            HStack(spacing:6) {
                Image(systemName:"plus").font(.system(size:12,weight:.medium))
                if !stacked { Text(ui("新建事件","New Event")).font(.system(size: WorkspaceTokens.TypeSize.support)) }
            }.frame(minWidth:24,minHeight:26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(ui("新建空事件","Create Empty Event"))
        .contextMenu {
            Button(ui("新建空事件…","New Empty Event…")) { create(false) }
            Button(ui("用所选素材新建事件…","New Event with Selection…")) { create(true) }.disabled(model.mediaSelection.isEmpty)
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:3) {
                Button {
                    focused = true
                    model.focusArea(.events)
                    model.eventExpanded.toggle()
                } label:{
                    HStack(spacing:5) {
                        Image(systemName:"chevron.right").font(.system(size:9,weight:.semibold))
                            .rotationEffect(.degrees(model.eventExpanded ? 90 : 0))
                            .animation(WorkspaceMotion.control(),value:model.eventExpanded)
                        Image(systemName:"rectangle.stack").font(.system(size:12))
                        Text(model.eventExpanded ? model.title : model.selectedEvent?.name ?? ui("事件","Events"))
                            .font(.system(size: WorkspaceTokens.TypeSize.support,weight:.semibold)).lineLimit(1)
                            .frame(maxWidth:.infinity,alignment:.leading)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help(model.title)
                if stacked { add }
            }.padding(.horizontal,9).frame(height:32)
            if model.eventExpanded {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing:1) {
                            row(.all,ui("全部素材","All Media"),"square.grid.2x2",model.project.assets.count).id(EventFilter.all)
                            row(.unassigned,ui("未分类","Unassigned"),"tray",model.project.assets.count - Set(model.book.events.flatMap(\.members)).count).id(EventFilter.unassigned)
                            ForEach(model.book.events,id:\.id) { event in
                                item(event).id(EventFilter.event(event.id))
                            }
                            Rectangle().fill(endTarget ? Theme.accent : .clear).frame(height:8)
                                .onDrop(of:[.plainText],isTargeted:$endTarget) { drop($0,into:nil) }
                        }.padding(.horizontal,6)
                    }
                    .onChange(of:model.eventFilter,initial:true) { _, to in proxy.scrollTo(to) }
                }
            } else { Spacer(minLength:0) }
            if !stacked { add.padding(.horizontal,12).padding(.bottom,5) }
        }.foregroundStyle(Theme.text)
        .background(Theme.bg.opacity(0.32))
        .overlay(Rectangle().strokeBorder(focused && model.editorArea == .events ? Theme.ink.opacity(0.24) : .clear).allowsHitTesting(false))
        .focusable().focusEffectDisabled().focused($focused)
        .onChange(of:focused) { _, on in if on { model.focusArea(.events) } }
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.rightArrow) { guard editing == nil else { return .ignored }; model.eventExpanded = true; return .handled }
        .onKeyPress(.leftArrow) { guard editing == nil else { return .ignored }; model.eventExpanded = false; return .handled }
        .onKeyPress(.return) {
            guard let item = model.selectedEvent else { return .ignored }
            editing = item.id
            return .handled
        }
    }
}
