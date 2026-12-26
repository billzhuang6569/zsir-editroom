import SwiftUI
import AppKit
import Combine

/// Both layouts operate on one ordered set of occurrence IDs. The overlapping
/// sheets behind the front card are purely visual and have no drop targets.
struct AgentSelectionList: View {
    let model: EditorModel
    @ObservedObject var session: InterviewSession
    @ObservedObject var pointer: AgentPointer
    let board: AgentBoard
    let compact: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var playbackRow:UUID?
    @State private var sourceDetail:UUID?
    private var stacked:Bool { !pointer.table && !pointer.expanded && board.count > 1 }
    private var grouped:Bool { !pointer.table && !stacked }
    private var unavailable:Bool { session.busy || model.cutInFlight || model.cutRecoveryPending }
    private var targetTimes: [Double] {
        session.positions(in:board,end:model.project.duration)
    }

    var body: some View {
        let times = targetTimes
        VStack(spacing:8) {
            HStack(spacing:6) {
                Text(ui("\(board.count) 段原话",board.count == 1 ? "1 quote" : "\(board.count) quotes"))
                    .font(.system(size:15,weight:.semibold)).lineLimit(1)
                Text("·").foregroundStyle(Theme.textDim)
                Text(seconds(board.seconds)).font(.system(size: WorkspaceTokens.TypeSize.support)).monospacedDigit().foregroundStyle(Theme.textDim)
                Spacer(minLength:0)
                listenAll
                HStack(spacing:1) {
                    mode("rectangle.stack",ui("卡片","Cards"),false)
                    mode("list.bullet",ui("列表","List"),true)
                }
                .padding(2).background(Theme.well,in:RoundedRectangle(cornerRadius:8))
            }.frame(height:30)
            if pointer.table { columns }
            VStack(spacing:0) {
                ForEach(Array(board.rows.prefix(stacked ? 1 : board.count).enumerated()),id:\.element.id) { i,row in
                    pick(row,at:i,target:times[i])
                        .overlay(alignment:.top) {
                            if pointer.insertion == i { guide.offset(y:-1) }
                        }
                        .overlay(alignment:.bottom) {
                            if pointer.insertion == board.count && i == board.count-1 { guide.offset(y:1) }
                        }
                }
            }
            .background(grouped ? Theme.raised : Color.clear,in:RoundedRectangle(cornerRadius:12))
            .clipShape(RoundedRectangle(cornerRadius:pointer.table ? 0 : 12))
            .overlay {
                if grouped { RoundedRectangle(cornerRadius:12).strokeBorder(Theme.stroke).allowsHitTesting(false) }
            }
            .background(AgentListBounds(pointer:pointer))
            .background(alignment:.bottom) {
                if stacked {
                    ZStack {
                        if board.count > 2 { sheet(inset:16,dy:10) }
                        sheet(inset:8,dy:5)
                    }.allowsHitTesting(false).accessibilityHidden(true)
                }
            }.padding(.bottom,stacked ? (board.count > 2 ? 10 : 5) : 0)
            if !pointer.table && board.count > 1 {
                Button {
                    pointer.expanded.toggle()
                } label: {
                    HStack(spacing:5) {
                        Text(stacked ? ui("展开全部 \(board.count) 段","Show all \(board.count) clips") : ui("收起卡片","Collapse cards"))
                        Image(systemName:"chevron.down").font(.system(size:10,weight:.semibold))
                            .rotationEffect(.degrees(stacked ? 0 : 180))
                    }.frame(maxWidth:.infinity,minHeight:24).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(Theme.textDim).font(.system(size: WorkspaceTokens.TypeSize.support,weight:.medium))
                    .accessibilityIdentifier("agent.expand")
            }
        }
        .animation(reduce ? nil : WorkspaceMotion.panel,value:pointer.expanded)
        .animation(reduce ? nil : WorkspaceMotion.control(),value:pointer.table)
        .onReceive(playbackFrames) { id in
            if playbackRow != id { playbackRow = id }
        }
        .onChange(of:session.listeningAll) { _,playing in if !playing { playbackRow = nil } }
        .onDisappear { pointer.hover = nil }
    }

    private var playbackFrames:AnyPublisher<UUID?,Never> {
        guard session.listeningAll, let clock = model.interviewMonitor?.clock else {
            return Empty().eraseToAnyPublisher()
        }
        let ranges = board.order.compactMap { id in session.playbackRows[id].map { (id,$0) } }
        return clock.$frame.map { frame in ranges.first(where:{ $0.1.contains(frame) })?.0 }
            .removeDuplicates().eraseToAnyPublisher()
    }

    private var guide:some View {
        Capsule().fill(Theme.accent).frame(height:2).allowsHitTesting(false)
    }
    private var listenAll:some View {
        let playing = model.interviewMonitor != nil && session.listeningAll
        let title = playing ? ui("停止连播","Stop playback") : ui("连播原话","Play all quotes")
        return Button {
            if playing { model.stopInterviewPreview() }
            else {
                perform {
                    try session.listenAll(on:model)
                    if stacked { pointer.expanded = true }
                }
            }
        } label: {
            HStack(spacing:5) {
                Image(systemName:playing ? "stop.fill" : "play").font(.system(size:10,weight:.medium))
                Text(playing ? ui("停止","Stop") : ui("连播","Play all")).lineLimit(1)
            }
            .font(.system(size:WorkspaceTokens.TypeSize.support,weight:.medium))
            .padding(.horizontal,8).frame(minHeight:28)
            .background(Theme.button,in:RoundedRectangle(cornerRadius:6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(unavailable).help(title).accessibilityLabel(title)
        .accessibilityIdentifier("agent.playAll")
    }
    private func sheet(inset:CGFloat,dy:CGFloat) -> some View {
        RoundedRectangle(cornerRadius:10).fill(Theme.raised)
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(Theme.ink.opacity(0.11)))
            .frame(height:24).padding(.horizontal,inset).offset(y:dy)
    }

    private func mode(_ icon:String,_ help:String,_ table:Bool) -> some View {
        let selected = pointer.table == table
        return Button {
            pointer.hover = nil; pointer.table = table
        } label: {
            Image(systemName:icon).font(.system(size:13,weight:.medium))
                .foregroundStyle(selected ? Theme.text : Theme.textDim)
                .frame(width:30,height:24).background(selected ? Theme.buttonHover : Color.clear,in:RoundedRectangle(cornerRadius:6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(table ? "agent.list" : "agent.cards")
        .background(MagicAnchor(key:table ? "agent.list" : "agent.cards"))
    }

    private var columns:some View {
        HStack(spacing:6) {
            Text(ui("顺序","#")).frame(width:38,alignment:.leading)
            Text(ui("内容","Clip")).frame(maxWidth:.infinity,alignment:.leading)
            Text(ui("来源","Source")).frame(width:64)
            Text(session.placedStart == nil || session.arrangement != nil ? ui("待入位置","Insert at") : ui("已入位置","Added at")).frame(width:61,alignment:.trailing)
        }.font(.system(size: WorkspaceTokens.TypeSize.micro,weight:.medium)).foregroundStyle(Theme.textDim)
            .padding(.horizontal,5).frame(height:17).lineLimit(1)
    }

    private func pick(_ row:AgentPick,at i:Int,target:Double) -> some View {
        let hovered = pointer.hover == row.id
        let showing = pointer.openRows.contains(row.id)
        let current = model.interviewMonitor != nil &&
            (session.listening == row.id || (session.listeningAll && playbackRow == row.id))
        let radius:CGFloat = stacked ? 12 : 0
        return VStack(alignment:.leading,spacing:0) {
            if pointer.table {
                HStack(alignment:.center,spacing:6) {
                    HStack(spacing:1) {
                        Text("\(i+1)").font(Theme.mono(11)).frame(minWidth:12)
                            .foregroundStyle(current ? Theme.accentLabel : Theme.textDim).allowsHitTesting(false)
                        play(row,at:i)
                    }.frame(width:38,alignment:.leading)
                    VStack(alignment:.leading,spacing:4) {
                        Text(verbatim:row.text).lineLimit(showing ? nil : 2)
                            .font(.system(size:WorkspaceTokens.TypeSize.control)).foregroundStyle(Theme.text)
                            .lineSpacing(3)
                        if let reason = row.reason {
                            AgentSelectionReason(reason:reason,lineLimit:showing ? nil : 2)
                        }
                    }
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .fixedSize(horizontal:false,vertical:true).allowsHitTesting(false)
                    tag(row).frame(width:64)
                    VStack(alignment:.trailing,spacing:3) {
                        Text(clock(target)).font(Theme.mono(11))
                            .help(Timecode.string(target,fps:model.project.fps))
                        Text(seconds(board.evidence.time.seconds(row.frameCount)))
                            .font(.system(size:WorkspaceTokens.TypeSize.micro)).monospacedDigit()
                    }.foregroundStyle(Theme.textDim)
                        .frame(width:61,alignment:.trailing).allowsHitTesting(false)
                }
                .padding(.horizontal,5).padding(.vertical,9).frame(minHeight:46)
                .overlay(alignment:.top) { Rectangle().fill(Theme.stroke).frame(height:1).allowsHitTesting(false) }
            } else {
                VStack(alignment:.leading,spacing:5) {
                    HStack(spacing:6) {
                        Image(systemName:"line.3.horizontal").font(.system(size:10)).accessibilityHidden(true)
                        Text(String(format:"%02d",i+1)).font(Theme.mono(11,.semibold))
                            .foregroundStyle(current ? Theme.accentLabel : Theme.textDim)
                        tag(row)
                        Spacer(minLength:0)
                        Text(seconds(board.evidence.time.seconds(row.frameCount))).font(.system(size: WorkspaceTokens.TypeSize.support))
                            .monospacedDigit().fixedSize()
                        play(row,at:i)
                    }.foregroundStyle(Theme.textDim)
                    quote(row,withContext:showing)
                        .font(.system(size:14,weight:current ? .medium : .regular)).lineSpacing(5)
                        .lineLimit(stacked ? (compact ? 2 : 4) : nil)
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .fixedSize(horizontal:false,vertical:true).allowsHitTesting(false)
                    if let reason = row.reason {
                        AgentSelectionReason(reason:reason,lineLimit:stacked ? (compact ? 1 : 2) : nil)
                            .allowsHitTesting(false)
                    }
                }.padding(.horizontal,12).padding(.top,9).padding(.bottom,12)
                    .overlay(alignment:.top) {
                        if grouped && i > 0 { Rectangle().fill(Theme.stroke).frame(height:1).allowsHitTesting(false) }
                    }
            }
            if sourceDetail == row.id {
                sourceDetails(row)
                    .padding(.horizontal,12).padding(.bottom,10)
            }
        }
        .backgroundPreferenceValue(ChipActions.self) { anchors in
            GeometryReader { proxy in
                ContentDragHandle(model:model,origin:.agent(row.id),actions:anchors.mapValues { proxy[$0] })
                    .frame(width:proxy.size.width,height:proxy.size.height)
                    .allowsHitTesting(!unavailable)
            }
        }
        .background(current ? Theme.accent.opacity(0.10) : hovered ? Theme.buttonHover : stacked ? Theme.raised : Color.clear,
                    in:RoundedRectangle(cornerRadius:radius,style:.continuous))
        .overlay(alignment:.leading) {
            if current { Rectangle().fill(Theme.accent).frame(width:2).allowsHitTesting(false) }
        }
        .overlay {
            if stacked {
                RoundedRectangle(cornerRadius:radius,style:.continuous)
                    .strokeBorder(Theme.ink.opacity(hovered ? 0.2 : 0.09)).allowsHitTesting(false)
            }
        }
        .onHover { inside in
            if inside && !unavailable { pointer.hover = row.id }
            else if pointer.hover == row.id { pointer.hover = nil }
        }
        .animation(reduce ? nil : WorkspaceMotion.control(hovered),value:hovered)
        .accessibilityElement(children:.contain)
        .accessibilityLabel(ui("第 \(i+1) 段","Clip \(i+1)"))
        .accessibilityValue(current ? ui("正在试听","Playing") : "")
        .accessibilityHint(ui("拖到时间线或在列表中调整顺序","Drag to the timeline or reorder in this list"))
        .contextMenu {
            Button(ui("加入时间线","Add to timeline")) { session.insert([row.id],on:model,at:model.project.duration) }
            Button(ui("定位来源","Go to source")) { perform { try session.locate(row.id,on:model) } }
            Divider()
            Button(ui("上移","Move up")) { session.movePick(row.id,before:i-1,on:model) }.disabled(i==0)
            Button(ui("下移","Move down")) { session.movePick(row.id,before:i+2,on:model) }.disabled(i+1==board.count)
            Divider()
            Button(ui("从列表移除","Remove from list")) { session.removePick(row.id,on:model) }
        }
        .disabled(unavailable)
        .id(row.id)
    }

    private func quote(_ row:AgentPick,withContext:Bool) -> Text {
        let pre = !withContext || row.before.isEmpty ? "" : row.before+" "
        let post = !withContext || row.after.isEmpty ? "" : " "+row.after
        return Text(verbatim:pre).foregroundColor(Theme.textDim)
            + Text(verbatim:row.text).foregroundColor(Theme.text)
            + Text(verbatim:post).foregroundColor(Theme.textDim)
    }

    private func play(_ row:AgentPick,at index:Int) -> some View {
        let playing = session.listening == row.id && model.interviewMonitor != nil
        let title = playing ? ui("停止试听","Stop") : ui("试听第 \(index+1) 段","Play clip \(index+1)")
        let side:CGFloat = pointer.table ? 24 : 28
        return Button { perform { try session.listen(row.id,on:model) } } label: {
            Image(systemName:playing ? "stop.fill" : "play.fill").font(.system(size:11,weight:.medium))
                .offset(x:playing ? 0 : 0.8).foregroundStyle(playing ? Theme.onText : Theme.text)
                .frame(width:side,height:side)
                .background(playing ? Theme.text : Theme.ink.opacity(pointer.table ? 0.04 : 0.08),in:Circle())
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
            .anchorPreference(key:ChipActions.self,value:.bounds) { ["play":$0] }
    }

    private func tag(_ row:AgentPick) -> some View {
        let asset = row.item.selection.assetID.flatMap(model.project.asset)
        let sourceName = asset?.name ?? model.timelineTitle
        let t = board.evidence.time.seconds(row.frames.first?.lowerBound ?? 0)
        let label = ui("定位到","Go to ") + sourceName + " · " + Timecode.string(t,fps:board.evidence.time.fps)
        return Button {
            perform {
                try session.locate(row.id,on:model)
                sourceDetail = sourceDetail == row.id ? nil : row.id
            }
        } label: {
            HStack(spacing:4) {
                if !pointer.table || t < 3600 {
                    Image(systemName:asset == nil ? "film" : "rectangle.stack").font(.system(size:10))
                }
                if !pointer.table {
                    Text(sourceName).lineLimit(1).truncationMode(.middle).font(.system(size: WorkspaceTokens.TypeSize.micro))
                }
                Text(clock(t)).font(Theme.mono(pointer.table ? 10 : 10.5)).fixedSize()
            }.lineLimit(1).foregroundStyle(Theme.textDim)
                .padding(.horizontal,pointer.table ? 4 : 7).frame(height:24)
                .background(Theme.ink.opacity(pointer.table ? 0.065 : 0),in:RoundedRectangle(cornerRadius:5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
            .accessibilityValue(sourceDetail == row.id ? ui("已展开来源","Source details expanded") : "")
            .anchorPreference(key:ChipActions.self,value:.bounds) { ["source":$0] }
    }

    private func sourceDetails(_ row:AgentPick) -> some View {
        let asset = row.item.selection.assetID.flatMap(model.project.asset)
        let time = board.evidence.time
        let ranges = row.frames.map { span in
            let start = Timecode.string(time.seconds(span.lowerBound),fps:time.fps)
            let end = Timecode.string(time.seconds(span.upperBound),fps:time.fps)
            return "\(start)–\(end)"
        }
        return VStack(alignment:.leading,spacing:3) {
            Text(asset?.name ?? model.timelineTitle)
                .font(.system(size:WorkspaceTokens.TypeSize.support)).lineLimit(1).truncationMode(.middle)
            Text(ranges.joined(separator:" · ")).font(Theme.mono(11)).lineLimit(2)
        }
        .foregroundStyle(Theme.textDim).allowsHitTesting(false)
        .accessibilityElement(children:.combine)
        .accessibilityLabel(asset == nil ? ui("成片范围","Timeline range") : ui("素材范围","Source range"))
        .accessibilityValue(([asset?.name ?? model.timelineTitle]+ranges).joined(separator:" · "))
    }
    private func seconds(_ d:Double) -> String { String(format:ui("%.1f 秒","%.1f s"),d) }
    private func clock(_ t:Double) -> String {
        let s = InterviewEvidence.clock(t)
        return t < 3600 ? String(s.suffix(5)) : s
    }
    private func perform(_ action:() throws -> Void) {
        do { try action() } catch { session.problem = InterviewSession.message(error) }
    }
}

struct AgentSelectionReason:View {
    let reason:String
    let lineLimit:Int?

    var body:some View {
        Text(ui("理由","Why selected") + " · " + reason)
            .font(.system(size:WorkspaceTokens.TypeSize.support))
            .foregroundStyle(Theme.textDim)
            .lineSpacing(3)
            .lineLimit(lineLimit)
            .fixedSize(horizontal:false,vertical:true)
            .accessibilityIdentifier("agent.selectionReason")
    }
}

private struct AgentListBounds:NSViewRepresentable {
    let pointer:AgentPointer
    // SwiftUI also creates off-window copies for sizing an inline attachment.
    // Only the attached instance may own AppKit's drag coordinates.
    final class Bounds:NSView {
        weak var pointer:AgentPointer?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { pointer?.list = self }
        }
        override func layout() {
            super.layout()
            if window != nil { pointer?.list = self }
        }
    }
    func makeNSView(context:Context) -> Bounds { Bounds() }
    func updateNSView(_ view:Bounds,context:Context) {
        view.pointer = pointer
        if view.window != nil { pointer.list = view }
    }
}
