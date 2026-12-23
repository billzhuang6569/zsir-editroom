import SwiftUI
import AppKit

/// Both layouts operate on one ordered set of occurrence IDs. The overlapping
/// sheets behind the front card are purely visual and have no drop targets.
struct AgentSelectionList: View {
    let model: EditorModel
    @ObservedObject var session: InterviewSession
    @ObservedObject var pointer: AgentPointer
    let board: AgentBoard
    let compact: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    private var stacked:Bool { !pointer.table && !pointer.expanded && board.count > 1 }
    private var unavailable:Bool { session.busy || model.cutInFlight || model.cutRecoveryPending }
    private var targetTimes: [Double] {
        session.positions(in:board,end:model.project.duration)
    }

    var body: some View {
        let times = targetTimes
        VStack(spacing:8) {
            HStack(spacing:6) {
                Text(ui("\(board.count) 个片段",board.count == 1 ? "1 clip" : "\(board.count) clips"))
                    .font(.system(size: WorkspaceTokens.TypeSize.control,weight:.semibold))
                Text("·").foregroundStyle(Theme.textDim)
                Text(seconds(board.seconds)).font(.system(size: WorkspaceTokens.TypeSize.support)).monospacedDigit().foregroundStyle(Theme.textDim)
                Spacer(minLength:0)
                HStack(spacing:1) {
                    mode("rectangle.stack",ui("卡片","Cards"),false)
                    mode("list.bullet",ui("列表","List"),true)
                }
                .padding(2).background(Theme.well,in:RoundedRectangle(cornerRadius:8))
            }.frame(height:30)
            if pointer.table { columns }
            VStack(spacing:pointer.table ? 0 : 8) {
                ForEach(Array(board.rows.prefix(stacked ? 1 : board.count).enumerated()),id:\.element.id) { i,row in
                    pick(row,at:i,target:times[i])
                        .overlay(alignment:.top) {
                            if pointer.insertion == i { guide.offset(y:pointer.table ? -1 : -5) }
                        }
                        .overlay(alignment:.bottom) {
                            if pointer.insertion == board.count && i == board.count-1 { guide.offset(y:pointer.table ? 1 : 5) }
                        }
                }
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
        .onDisappear { pointer.hover = nil }
    }

    private var guide:some View {
        Capsule().fill(Theme.accent).frame(height:2).allowsHitTesting(false)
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
        let radius:CGFloat = pointer.table ? 5 : 11
        return Group {
            if pointer.table {
                HStack(alignment:.center,spacing:6) {
                    HStack(spacing:1) {
                        Text("\(i+1)").font(Theme.mono(11)).frame(minWidth:12)
                            .foregroundStyle(Theme.textDim).allowsHitTesting(false)
                        play(row,at:i)
                    }.frame(width:38,alignment:.leading)
                    Text(row.text).lineLimit(showing ? nil : 2)
                        .font(.system(size: WorkspaceTokens.TypeSize.control)).foregroundStyle(Theme.text)
                        .lineSpacing(3).frame(maxWidth:.infinity,alignment:.leading)
                        .fixedSize(horizontal:false,vertical:true).allowsHitTesting(false)
                    tag(row).frame(width:64)
                    Text(clock(target)).font(Theme.mono(11)).foregroundStyle(Theme.textDim)
                        .frame(width:61,alignment:.trailing)
                        .help(Timecode.string(target,fps:model.project.fps)).allowsHitTesting(false)
                }
                .padding(.horizontal,5).padding(.vertical,9).frame(minHeight:46)
                .overlay(alignment:.top) { Rectangle().fill(Theme.stroke).frame(height:1).allowsHitTesting(false) }
            } else {
                VStack(alignment:.leading,spacing:9) {
                    HStack(spacing:6) {
                        Image(systemName:"circle.grid.2x2.fill").font(.system(size:10))
                        Text(String(format:"%02d",i+1)).font(Theme.mono(11,.medium))
                        tag(row)
                        Spacer(minLength:0)
                        Text(seconds(board.evidence.time.seconds(row.frameCount))).font(.system(size: WorkspaceTokens.TypeSize.support))
                            .monospacedDigit().fixedSize()
                        play(row,at:i)
                    }.foregroundStyle(Theme.textDim)
                    quote(row).font(.system(size: WorkspaceTokens.TypeSize.reading,weight:.regular)).lineSpacing(5)
                        .lineLimit(stacked ? (compact ? 2 : 4) : nil)
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .fixedSize(horizontal:false,vertical:true).allowsHitTesting(false)
                }.padding(.horizontal,12).padding(.top,9).padding(.bottom,13)
            }
        }
        .backgroundPreferenceValue(ChipActions.self) { anchors in
            GeometryReader { proxy in
                ContentDragHandle(model:model,origin:.agent(row.id),actions:anchors.mapValues { proxy[$0] })
                    .frame(width:proxy.size.width,height:proxy.size.height)
                    .allowsHitTesting(!unavailable)
            }
        }
        .background(hovered ? Theme.buttonHover : (pointer.table ? Color.clear : Theme.raised),
                    in:RoundedRectangle(cornerRadius:radius,style:.continuous))
        .overlay {
            if !pointer.table {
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
        .accessibilityHint(ui("拖到时间线或在列表中调整顺序","Drag to the timeline or reorder in this list"))
        .contextMenu {
            Button(ui("加入时间线","Add to timeline")) { session.insert([row.id],on:model,at:model.project.duration) }
            Button(ui("定位来源","Go to source")) { perform { try session.locate(row.id,on:model) } }
            if let d = session.draft, session.selectionOnly, let index = InterviewIntent(session.request).targetIndex,
               d.plan.segments.indices.contains(index) {
                Button(ui("替换第 \(index+1) 段","Replace clip \(index+1)")) {
                    perform { try session.replace(index,with:row.candidate,on:model) }
                }
            }
            Divider()
            Button(ui("上移","Move up")) { session.movePick(row.id,before:i-1,on:model) }.disabled(i==0)
            Button(ui("下移","Move down")) { session.movePick(row.id,before:i+2,on:model) }.disabled(i+1==board.count)
            Divider()
            Button(ui("从列表移除","Remove from list")) { session.removePick(row.id,on:model) }
        }
        .disabled(unavailable)
        .id(row.id)
    }

    private func quote(_ row:AgentPick) -> Text {
        let pre = row.before.isEmpty ? "" : row.before+" "
        let post = row.after.isEmpty ? "" : " "+row.after
        return Text(verbatim:pre).foregroundColor(Theme.textDim)
            + Text(verbatim:row.text).foregroundColor(Theme.text).fontWeight(.medium)
            + Text(verbatim:post).foregroundColor(Theme.textDim)
    }

    private func play(_ row:AgentPick,at index:Int) -> some View {
        let playing = session.listening == row.id && model.interviewMonitor != nil
        let title = playing ? ui("停止试听","Stop") : ui("试听第 \(index+1) 段","Play clip \(index+1)")
        let side:CGFloat = pointer.table ? 23 : 26
        return Button { perform { try session.listen(row.id,on:model) } } label: {
            Image(systemName:playing ? "stop.fill" : "play.fill").font(.system(size:11,weight:.medium))
                .offset(x:playing ? 0 : 0.8).foregroundStyle(playing ? Theme.accent : Theme.text)
                .frame(width:side,height:side).background(Theme.ink.opacity(pointer.table ? 0.04 : 0.08),in:Circle())
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
            .anchorPreference(key:ChipActions.self,value:.bounds) { ["play":$0] }
    }

    private func tag(_ row:AgentPick) -> some View {
        let asset = row.item.selection.assetID.flatMap(model.project.asset)
        let sourceName = asset?.name ?? model.timelineTitle
        let t = board.evidence.time.seconds(row.frames.first?.lowerBound ?? 0)
        let label = ui("定位到","Go to ") + sourceName + " · " + Timecode.string(t,fps:model.project.fps)
        return Button { perform { try session.locate(row.id,on:model) } } label: {
            HStack(spacing:4) {
                if !pointer.table || t < 3600 {
                    Image(systemName:asset == nil ? "film" : "rectangle.stack").font(.system(size:10))
                }
                if !pointer.table {
                    Text(sourceName).lineLimit(1).truncationMode(.middle).font(.system(size: WorkspaceTokens.TypeSize.micro))
                }
                Text(clock(t)).font(Theme.mono(pointer.table ? 10 : 10.5)).fixedSize()
            }.lineLimit(1).foregroundStyle(Theme.chip)
                .padding(.horizontal,pointer.table ? 4 : 7).frame(height:22)
                .background(Theme.ink.opacity(0.065),in:RoundedRectangle(cornerRadius:5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
            .anchorPreference(key:ChipActions.self,value:.bounds) { ["source":$0] }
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
