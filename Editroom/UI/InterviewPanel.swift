import SwiftUI
import AppKit

/// Mount the normal viewer against a disposable read-only edit for the audition.
struct InterviewViewer: View {
    @ObservedObject var model: EditorModel
    var body: some View {
        if let monitor = model.interviewMonitor {
            PreviewView(model:monitor)
                .id(ObjectIdentifier(monitor))
                .overlay(alignment:.topLeading) {
                    Button { model.stopInterviewPreview(restoring:true) } label: {
                        HStack(spacing:8) {
                            Image(systemName:"waveform").foregroundStyle(Theme.accent)
                            Text(model.interview.auditionLabel).lineLimit(1)
                            Divider().frame(height:12)
                            Text(ui("返回原片","Return to original"))
                            Image(systemName:"xmark").font(.system(size:10,weight:.bold))
                        }
                        .font(.system(size: WorkspaceTokens.TypeSize.support,weight:.semibold))
                        .foregroundStyle(Theme.text).padding(.horizontal,12).frame(height:32)
                        .background(Theme.panel.opacity(0.96),in:Capsule())
                    }.buttonStyle(.plain).padding(22)
                }
        } else { PreviewView(model:model) }
    }
}

struct InterviewPanel: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var session: InterviewSession
    let compact: Bool
    var narrow = false
    @State private var composing = false
    @State private var composerHeight:CGFloat = 23
    @State private var showAttachment = false
    @State private var initialScript = ""
    @State private var hasCLI = true
    @State private var modelsOpen = false
    @State private var mentions = AgentMentionController()
    @State private var latestTop:CGFloat = 0
    @State private var latestID = ""
    private var marked:SourcePlacement? { try? model.explicitSource() }
    @State private var checking = false
    @State private var localStatus = ""
    private var hasText: Bool { !session.input.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    private var active: Bool { model.interviewMonitor != nil }
    private var scope: String {
        if let first = session.references.first {
            return session.references.count == 1 ? first.name : ui("引用 \(session.references.count) 个片段","\(session.references.count) references")
        }
        switch try? session.scope(on:model) {
        case .timeline: return ui("时间线","Timeline")+" · "+model.timelineTitle
        case .range(let lo,let hi): return "\(InterviewEvidence.clock(lo)) – \(InterviewEvidence.clock(hi))"
        case .asset(let id): return ui("素材","Source")+" · "+(model.project.asset(id)?.name ?? "")
        case .words(let s): return ui("选中文字","Selected text")+" · "+seconds(s.length)
        case .excerpts(let picks): return ui("文稿手选 · \(picks.count) 处","\(picks.count) excerpts")
        case nil: return ui("请缩小选区","Reduce the selection")
        }
    }
    private var outdated: Bool {
        guard session.lastAction == nil, let e = session.board?.evidence else { return false }
        return model.cutStamp != e.stamp
    }
    private var receipt: CutReceipt? {
        let slot = model.book.current.slot
        if session.lastAction == .inspect || session.problem != nil { return nil }
        guard let receipt = session.currentReceipt, receipt.slot == slot, !["undo_round","redo"].contains(receipt.tool) else { return nil }
        return receipt
    }

    @State private var showingHistory = false
    @State private var webHeight:CGFloat = 52
    @State private var webFailed = false
    @State private var deliveryHeights: [String:CGFloat] = [:]
    @State private var deliveryTops: [String:CGFloat] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var thread:[InterviewSession.Message] {
        let current = session.currentMessage
        let recent = current.request.isEmpty && current.reply.isEmpty && current.delivery == nil && !session.busy ? [] : [current]
        return ((showingHistory ? session.history : Array(session.history.suffix(6))) + recent).map { item in
            var message = item
            // The inline heading already contains the clip count.
            if let n = item.delivery?.rows.count, item.reply == ui("选出了 \(n) 段。","Selected \(n) clips.") {
                message.reply = ""
            }
            return message
        }
    }

    var body: some View {
        VStack(spacing:0) {
            header
            Rectangle().fill(Theme.stroke).frame(height:1)
            messageArea
            .overlay {
                if modelsOpen { AgentModelPicker(session:session) { modelsOpen = false } }
                else { AgentMentionOverlay(controller:mentions,model:model,session:session) }
            }
            composer
        }
        .font(.system(size: WorkspaceTokens.TypeSize.control))
        .foregroundStyle(Theme.text)
        .background(Theme.panel)
        .onAppear { hasCLI = session.agent.cli != nil }
        .onDisappear { mentions.close(); modelsOpen = false }
        .onChange(of:session.agent) { _,agent in modelsOpen = false; hasCLI = agent.cli != nil }
        .onChange(of:session.busy) { _,busy in if busy { modelsOpen = false } }
        .onChange(of:session.viewIdentity) { _,_ in modelsOpen = false }
        .onChange(of:ObjectIdentifier(session)) { _,_ in
            mentions.close(); showingHistory = false; modelsOpen = false; hasCLI = session.agent.cli != nil
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in hasCLI = session.agent.cli != nil }
    }

    private var messageArea:some View {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment:.leading,spacing:compact ? 12 : 16) {
                        if session.history.count > 6 {
                            Button { showingHistory.toggle() } label: {
                                HStack(spacing:5) {
                                    Image(systemName:"clock.arrow.circlepath")
                                    Text(showingHistory ? ui("收起更早的对话","Hide older messages") : ui("更早的对话","Earlier messages"))
                                    Image(systemName:showingHistory ? "chevron.up" : "chevron.down").font(.system(size:9))
                                }.frame(maxWidth:.infinity,minHeight:20).contentShape(Rectangle())
                            }.buttonStyle(.plain).font(.system(size: WorkspaceTokens.TypeSize.micro)).foregroundStyle(Theme.textDim)
                        }
                        if !thread.isEmpty {
                            conversation.background(alignment:.topLeading) {
                                VStack(spacing:0) {
                                    Color.clear.frame(height:max(0,latestTop-5))
                                    Color.clear.frame(height:1).id("latest")
                                }.allowsHitTesting(false)
                            }
                        }
                        if let error = session.problem {
                            failure(error)
                        }
                        if let r = receipt, session.boardMessageID != session.messageID || session.lastAction != nil {
                            result(r)
                        } else if session.problem == nil && !session.busy && thread.isEmpty {
                            welcome
                        }
                    }
                    .padding(.horizontal,compact ? 13:16).padding(.vertical,compact ? 12 : 16)
                    .frame(maxWidth:.infinity,alignment:.topLeading).id("start")
                }
                .onChange(of:latestID) { _,_ in
                    if !showingHistory { proxy.scrollTo("latest",anchor:.top) }
                }
                .onChange(of:session.messageID) { _,_ in showingHistory = false }
                .onChange(of:session.busy) { _,busy in
                    if !busy && !showingHistory && session.boardMessageID == session.messageID {
                        proxy.scrollTo("latest",anchor:.top)
                    }
                }
                .onChange(of:session.problem) { _,error in if error != nil { proxy.scrollTo("latest",anchor:.top) } }
            }
    }

    private struct Attachment:Identifiable {
        let id:UUID
        let message:InterviewSession.Message
        var component:AgentReplyComponent? = nil
    }

    @ViewBuilder private var conversation:some View {
        let messages = thread
        let attached = messages.flatMap { message -> [Attachment] in
            var views = (message.parts ?? []).compactMap { part in
                part.component.map { Attachment(id:$0.id,message:message,component:$0) }
            }
            if message.delivery != nil || (message.id == session.messageID && session.referenceInsert != nil) {
                views.append(Attachment(id:message.id,message:message))
            }
            return views
        }
        if webFailed {
            ForEach(messages) { message in
                if !message.request.isEmpty {
                    Text(message.request).padding(10).background(Theme.button,in:RoundedRectangle(cornerRadius:11))
                        .frame(maxWidth:.infinity,alignment:.trailing)
                }
                if let parts = message.parts {
                    ForEach(parts.indices,id:\.self) { i in
                        if let text = parts[i].text { Text(text) }
                        if let card = parts[i].component { AgentComponentView(model:model,component:card) }
                    }
                } else if !message.reply.isEmpty { Text(message.reply).foregroundStyle(Theme.textDim) }
                attachment(message)
            }.textSelection(.enabled)
            if session.busy { AssistantProgress(model:model,session:session,translation:model.translation) }
        } else {
            // Reserve an in-flow space in each owning article. Keep a single web
            // surface, and retain the native drag targets, audition and undo paths.
            let sizes = Dictionary(uniqueKeysWithValues:attached.map {
                ($0.id.uuidString, deliveryHeights[$0.id.uuidString] ?? 1)
            })
            AgentThread(messages:messages,phase:session.busy ? phase : "",height:$webHeight,failed:$webFailed,
                        deliveries:sizes,onLayout:{ id,y,tops in
                            deliveryTops = tops
                            latestTop = y
                            latestID = id
                        })
                .frame(height:webHeight).frame(maxWidth:.infinity)
                .overlay(alignment:.topLeading) {
                    ZStack(alignment:.topLeading) {
                        ForEach(attached) { entry in
                            let key = entry.id.uuidString
                            let y = deliveryTops[key]
                            Group {
                                if let card = entry.component { AgentComponentView(model:model,component:card) }
                                else { attachment(entry.message) }
                            }
                                .frame(maxWidth:.infinity)
                                .fixedSize(horizontal:false,vertical:true)
                                .background(GeometryReader { g in
                                    Color.clear.preference(key:DeliverySizes.self,value:[key:ceil(g.size.height)])
                                })
                                .opacity(y == nil ? 0 : 1).allowsHitTesting(y != nil)
                                .offset(y:y ?? 0)
                        }
                    }
                }
                .onPreferenceChange(DeliverySizes.self) { sizes in
                    if deliveryHeights != sizes { deliveryHeights = sizes }
                }
        }
    }

    @ViewBuilder private func attachment(_ message:InterviewSession.Message) -> some View {
        if message.id == session.messageID, let plan = session.referenceInsert {
            referencePlacement(plan)
        } else if message.id == session.boardMessageID, let list = session.board {
            VStack(spacing:7) {
                AgentSelectionList(model:model,session:session,pointer:session.pointer,board:list,compact:compact)
                if session.draft != nil && session.draft?.key == list.draftKey && !outdated { draftOptions }
                placement(list)
            }.disabled(session.referenceInsert != nil)
        } else if let delivery = message.delivery {
            EarlierDelivery(model:model,owner:message.id,delivery:delivery,canRecall: !delivery.isDraft &&
                    delivery.stamp == model.cutStamp && session.placed == nil &&
                    session.draft == nil && session.arrangement == nil && session.referenceInsert == nil) {
                perform { try session.recall(message.id,on:model) }
            }.disabled(session.busy)
        }
    }

    private var phase:String {
        if model.captionRecognitionActive { return model.captionRecognitionMessage }
        if model.translation.active && !model.translation.message.isEmpty { return model.translation.message }
        return session.step.isEmpty ? ui("正在加入时间线","Adding clips") : session.step
    }

    private func failure(_ error:String) -> some View {
        VStack(alignment:.leading,spacing:9) {
            Label(UIStrings.notice(error),systemImage:"exclamationmark.circle")
                .font(.system(size: WorkspaceTokens.TypeSize.control)).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
            if ["识别","原话","静音","transcri","speech","muted"].contains(where:{ error.localizedCaseInsensitiveContains($0) }) { prepare }
            if !session.request.isEmpty && !session.busy {
                Button(ui("修改后重试","Edit and retry")) { insert(session.promptText) }.buttonStyle(.plain)
            }
        }.foregroundStyle(Theme.textDim)
    }

    private var header:some View {
        HStack(spacing:7) {
            Image(systemName:"sparkles").font(.system(size:14,weight:.medium)).foregroundStyle(Theme.accent)
            if !narrow {
                Text("Agent").font(.system(size:WorkspaceTokens.TypeSize.reading,weight:.semibold)).fixedSize()
                Rectangle().fill(Theme.stroke).frame(width:1,height:14).padding(.horizontal,3)
            }
            context.layoutPriority(1)
            Spacer(minLength:0)
            Rectangle().fill(Theme.stroke).frame(width:1,height:14)
            AgentPicker(session:session)
            Menu {
                Button(ui("新对话","New conversation")) { model.stopInterviewPreview(); session.reset() }.disabled(session.busy)
                Button(ui("字幕识别","Caption recognition")) { model.showAgentPanel(false); model.focusCaptions() }
                Divider()
                Button(ui("保护或解锁所选片段","Toggle protection on selected clips")) { model.toggleAgentLock() }.disabled(model.selection.isEmpty || session.busy)
                Button(model.edits.subtitleLocks.contains(model.book.current.slot) ? ui("解锁字幕","Unlock captions") : ui("保护字幕","Protect captions")) {
                    model.toggleAgentLock(subtitles:true)
                }.disabled(session.busy)
                Divider()
                Button(ui("连接设置…","Connection settings…")) { model.showAgents = true }
            } label: { Image(systemName:"ellipsis").font(.system(size:15,weight:.medium)).frame(width:24,height:28) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(ui("更多操作","More actions"))
            IconButton(symbol:"xmark",size:26,help:ui("返回检查器","Return to inspector")) { model.showAgentPanel(false) }
        }.padding(.leading,15).padding(.trailing,10).frame(height:compact ? 42 : 48)
    }

    private var draftOptions: some View {
        HStack(spacing:10) {
            Button {
                if active { model.stopInterviewPreview() }
                else { perform { try session.preview(on:model) } }
            } label: {
                Label(active ? ui("停止试听","Stop") : ui("连续试听","Play all"),
                      systemImage:active ? "stop.fill" : "play.fill")
            }
            Spacer(minLength:0)
            if session.canApply {
                Button(ui("另建时间线","New timeline")) { session.send(ui("应用到新时间线","Apply to new timeline"),on:model) }
            }
            Menu {
                if session.removedSegment != nil {
                    Button(ui("恢复上次移除的片段","Restore last clip")) { perform { try session.putBack(on:model) } }
                }
                Button(ui("丢弃草稿","Discard draft")) { session.reject(on:model) }
            } label:{ Image(systemName:"ellipsis").frame(width:24,height:26) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }.buttonStyle(.plain).font(.system(size: WorkspaceTokens.TypeSize.support,weight:.medium)).foregroundStyle(Theme.textDim).disabled(session.busy)
    }

    private func referencePlacement(_ plan:AgentReferenceInsert) -> some View {
        HStack {
            Button(ui("取消","Cancel")) { session.cancelReferenceInsert() }
                .buttonStyle(.plain).foregroundStyle(Theme.textDim)
            Spacer(minLength:0)
            if plan.context.stamp == model.cutStamp {
                positionButton(title:plan.title,move:false,detail:plan.detail,key:"agent.insertReference") {
                    session.confirmReferenceInsert(on:model)
                }
            } else {
                Text(ui("时间线已变化，请重新指定落点。","Timeline changed. Select a new position."))
                    .foregroundStyle(Theme.textDim)
            }
        }.font(.system(size: WorkspaceTokens.TypeSize.support,weight:.medium))
            .frame(height:compact ? 43:50)
            .overlay(alignment:.top) { Rectangle().fill(Theme.stroke).frame(height:1) }
            .disabled(session.busy)
    }

    private func positionButton(title:String,move:Bool,detail:String,key:String,action:@escaping ()->Void) -> some View {
        Button(action:action) {
            Label(title,systemImage:move ? "arrow.left.and.right" : "plus")
                .font(.system(size: WorkspaceTokens.TypeSize.control,weight:.semibold)).monospacedDigit().lineLimit(1)
                .padding(.horizontal,14).frame(height:32)
                .foregroundStyle(Theme.onText).background(Theme.text,in:Capsule())
        }.buttonStyle(.plain).accessibilityIdentifier(key)
            .background(MagicAnchor(key:key)).help(detail)
    }

    @ViewBuilder private func placement(_ list:AgentBoard) -> some View {
        HStack(spacing:8) {
            if let staged = session.arrangement, staged.stamp == model.cutStamp {
                Button(ui("取消","Cancel")) { session.cancelArrangement() }
                    .buttonStyle(.plain).foregroundStyle(Theme.textDim)
                Spacer(minLength:0)
                positionButton(title:staged.title,move:staged.moving,detail:staged.detail,key:"agent.confirmPosition") {
                    session.confirmArrangement(on:model)
                }
            } else {
                if session.canUndoPlacement(on:model) {
                    undo
                } else {
                    ViewThatFits(in:.horizontal) {
                        HStack(spacing:5) {
                            Image(systemName:"arrow.right.to.line")
                            Text(ui("末尾","End"))
                            Text(shortTime(model.project.duration)).monospacedDigit()
                        }.fixedSize()
                        Text(shortTime(model.project.duration)).monospacedDigit().fixedSize()
                    }
                    .foregroundStyle(Theme.textDim)
                    .help(ui("追加到「\(model.timelineTitle)」末尾","Append to the end of “\(model.timelineTitle)”"))
                }
                Spacer(minLength:0)
                Button {
                    session.insert(list.order,on:model,at:model.project.duration)
                } label: {
                    HStack(spacing:5) {
                        Image(systemName:"plus").font(.system(size:12,weight:.semibold))
                        Text(session.placed != nil || session.canUndoCopy(session.boardMessageID,on:model)
                                ? (list.count == 1 ? ui("再次加入","Add again") : ui("再次全部加入","Add all again"))
                                : (list.count == 1 ? ui("加入时间线","Add to timeline") : ui("全部加入时间线","Add all to timeline")))
                    }.font(.system(size: WorkspaceTokens.TypeSize.control,weight:.semibold)).lineLimit(1).fixedSize()
                        .foregroundStyle(Theme.onText).padding(.horizontal,14).frame(height:32)
                        .background(Theme.text,in:Capsule()).contentShape(Capsule())
                }.buttonStyle(.plain).layoutPriority(2)
                    .accessibilityIdentifier("agent.addAll")
                    .background(MagicAnchor(key:"agent.addAll"))
                    .help(ui("按列表顺序加入当前时间线末尾，可一次撤销。","Append in list order to the active timeline. Undo in one step."))
            }
        }.font(.system(size: WorkspaceTokens.TypeSize.support,weight:.medium))
            .frame(height:compact ? 43 : 50)
            .overlay(alignment:.top) { Rectangle().fill(Theme.stroke).frame(height:1) }
            .disabled(session.busy)
    }

    private var undo:some View {
        Button { session.undoPlacement(on:model) } label: {
            Label(ui("撤销","Undo"),systemImage:"arrow.uturn.backward")
                .padding(.horizontal,5).frame(minHeight:30).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("agent.undo")
            .background(MagicAnchor(key:"agent.undo"))
    }

    private func shortTime(_ t:Double) -> String {
        t < 3600 ? String(InterviewEvidence.clock(t).suffix(5)) : InterviewEvidence.clock(t)
    }

    private var contextName:String {
        guard narrow,session.references.isEmpty else { return scope }
        switch try? session.scope(on:model) {
        case .timeline: return model.timelineTitle
        case .asset(let id): return model.project.asset(id)?.name ?? scope
        default: return scope
        }
    }
    private var selectedModelName:String {
        guard let model = session.selectedModel else {
            return narrow ? ui("默认模型","Default") : ui("默认模型","Default model")
        }
        if narrow && model.title.hasPrefix("GPT-") { return String(model.title.dropFirst(4)) }
        return model.title
    }

    private var context: some View {
        HStack(spacing:7) {
            Menu {
                Button { session.clearReferences();session.wholeTimeline = false } label: {
                    if session.wholeTimeline { Text(ui("跟随当前选择","Follow selection")) }
                    else { Label(ui("跟随当前选择","Follow selection"),systemImage:"checkmark") }
                }
                Button { session.clearReferences();session.wholeTimeline = true } label: {
                    if session.wholeTimeline { Label(ui("整条时间线","Entire timeline"),systemImage:"checkmark") }
                    else { Text(ui("整条时间线","Entire timeline")) }
                }
            } label: {
                HStack(spacing:6) {
                    Image(systemName:session.references.isEmpty ? (session.wholeTimeline ? "film" : "scope") : "at").font(.system(size:12))
                    Text(contextName).lineLimit(1).truncationMode(.middle)
                    Image(systemName:"chevron.down").font(.system(size:10))
                }.frame(minHeight:26)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .disabled(session.busy)
            .accessibilityLabel(ui("选材范围","Selection scope"))
            .help(ui("选材范围。字幕识别使用当前时间线混音。","Scope for finding selects. Captions use the timeline mix."))
            if session.references.isEmpty, !session.wholeTimeline, let range = marked, !compact {
                Text(String(format:ui("I/O  %.2f 秒","I/O  %.2f s"),range.length(model.project.fps))).monospacedDigit().fixedSize()
            } else if !hasCLI {
                Button(ui("连接 \(session.agent.title)","Connect \(session.agent.title)")) { model.showAgents = true }
                    .buttonStyle(.plain).foregroundStyle(Theme.text)
            }
        }
        .font(.system(size: WorkspaceTokens.TypeSize.support,weight:.medium)).foregroundStyle(Theme.textDim)
        .lineLimit(1).help(scope)
    }

    private var welcome: some View {
        VStack(alignment:.leading,spacing:compact ? 8:12) {
            Text(model.project.assets.isEmpty ? ui("从素材开始","Start with footage") : ui("想怎么剪？","What would you like to edit?"))
                .font(.system(size:16,weight:.semibold))
            if model.project.assets.isEmpty {
                Text(ui("导入素材，或先打开一个项目。","Import footage or open a project."))
                    .font(.system(size: WorkspaceTokens.TypeSize.reading)).foregroundStyle(Theme.textDim)
                Button(ui("导入素材…","Import media…")) { model.showImportPanel() }
            } else {
                if !compact {
                    Text(ui("输入 @ 指定素材。选好片段后，可以直接拖到时间线。","Mention media with @. Drag any result to the timeline."))
                        .font(.system(size: WorkspaceTokens.TypeSize.control)).foregroundStyle(Theme.textDim).lineSpacing(3)
                }
                VStack(spacing:1) {
                    prompt("text.magnifyingglass",ui("找出三句关键原话","Find three key quotes"),
                           ui("只查不改，找三句最能概括受访者观点的原话，按出现顺序列出来。","Just find three key quotes in source order. Do not edit."))
                    if !session.wholeTimeline, marked != nil {
                        prompt("crop",ui("将选段追加到末尾","Append the marked range"),
                               ui("只用我刚标记的 I/O，追加到时间线末尾。","Append only my marked I/O to the end of the timeline."))
                    } else if model.project.captions == nil && !model.project.mixTargets.isEmpty {
                        prompt("captions.bubble",ui("识别中英混说字幕","Transcribe mixed speech"),
                               ui("识别字幕，中文和英文混说。","Transcribe mixed Chinese and English speech."))
                    } else {
                        prompt("scissors",ui("剪一版 45 秒短片","Draft a 45-second cut"),
                               ui("剪成 45 秒内的采访短版。保留完整观点、前提和数字，跳过提问与录制确认。","Make a 45s rough cut, keeping full answers, conditions and numbers. Skip recording checks."))
                    }
                    if model.project.captions != nil, case .timeline = try? session.scope(on:model) {
                        prompt("character.bubble",ui("添加独立英文字幕轨","Add English captions"),
                               ui("中文不动，译成英文放下面，小一号。","Translate into English below the original in smaller text."))
                    }
                }.padding(.horizontal,-8)
            }
        }.padding(.top,compact ? 0:10)
    }

    private var prepare: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:12) {
                Button {
                    checking = true
                    Task {
                        defer { checking = false }
                        do { localStatus = try await session.prepareLocal(on:model); session.problem = nil }
                        catch { localStatus = InterviewSession.message(error) }
                    }
                } label: { Label(checking ? ui("正在读取","Reading…") : ui("本机读取文稿","Read transcript on this Mac"),systemImage:"waveform") }
                .buttonStyle(.plain).disabled(checking || session.busy)
                Button(ui("查看字幕","View captions")) { model.showAgentPanel(false); model.focusCaptions() }.buttonStyle(.plain)
            }.font(.system(size: WorkspaceTokens.TypeSize.support,weight:.medium))
            if !localStatus.isEmpty { Text(UIStrings.notice(localStatus)).font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim) }
        }
    }

    private func prompt(_ icon:String,_ name:String,_ text:String)->some View {
        Button { insert(text) } label: {
            HStack(spacing:10) {
                Image(systemName:icon).font(.system(size:14,weight:.medium)).frame(width:18).foregroundStyle(Theme.textDim)
                Text(name).font(.system(size: WorkspaceTokens.TypeSize.control,weight:.medium)).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength:0)
                Image(systemName:"arrow.up.left").font(.system(size:12)).foregroundStyle(Theme.textDim)
            }
        }.buttonStyle(AssistantCommandStyle()).help(text)
    }

    private func result(_ r: CutReceipt) -> some View {
        let other = model.book.timelines.first { $0.slot == r.sourceSlot && $0.slot != r.slot }
        return VStack(alignment:.leading,spacing:9) {
            if r.tool == "apply_cut_draft" {
                Label(ui("已新建「\(model.timelineTitle)」","Created “\(model.timelineTitle)”"),systemImage:"checkmark.circle")
                    .font(.system(size: WorkspaceTokens.TypeSize.heading,weight:.semibold))
                Text(ui("\(r.count) 段 · \(r.frames) 帧","\(r.count) selections · \(r.frames) frames"))
                    .font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim)
            } else {
                Label(model.timelineTitle,systemImage:"film")
                    .lineLimit(1).truncationMode(.middle)
                    .font(.system(size: WorkspaceTokens.TypeSize.support,weight:.medium)).foregroundStyle(Theme.textDim)
            }
            let points = r.warnings.compactMap { $0.hasPrefix("review_segment_") ? Int($0.dropFirst("review_segment_".count)) : nil }.sorted()
            if !points.isEmpty {
                Text(ui("建议复听第 ","Review clips ") + points.map(String.init).joined(separator:"、") + ui(" 段"," ") + (r.warnings.contains("locked_retake") ? ui("，锁定段保留了改口"," · retake in locked clip") : ""))
                    .font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim)
            }
            HStack {
                if let other {
                    Button(ui("查看原版","View original")) { model.switchTimeline(other.slot) }.buttonStyle(.plain)
                }
                Spacer()
                if model.undoableCut == r.id {
                    Button(ui("撤销本轮","Undo")) { session.send(ui("撤销本轮","Undo"),on:model) }.buttonStyle(.plain)
                        .help(other == nil ? ui("撤销这次编辑","Undo this edit") : ui("将移除「\(model.timelineTitle)」并返回原版","Remove “\(model.timelineTitle)” and return to original"))
                }
            }
            if model.undoableCut != r.id {
                if model.edits.rounds[r.id]?.undone == true {
                    Text(ui("本轮修改已撤销。","This edit was undone.")).foregroundStyle(Theme.textDim)
                    if model.redoableCut == r.id {
                        Button(ui("重做本轮","Redo")) { session.send(ui("重做本轮","Redo"),on:model) }.buttonStyle(.plain)
                    }
                } else if model.edits.rounds[r.id] == nil {
                    Text(ui("素材导入等独立操作会保留在项目中。","Independent actions such as imports remain in the project.")).foregroundStyle(Theme.textDim)
                } else {
                    Text(ui("此后有其他修改。已保留当前版本。","There are newer edits. Your current version has been preserved.")).foregroundStyle(Theme.textDim)
                    Button(ui("定位首处片段差异","Find first difference")) {
                        if let point = model.changedCutLocation(r.id) { model.jumpContent(to:point) }
                        else { session.problem = ui("未发现片段边界或属性变化，请核对字幕、轨道、名称和素材池。","Clip boundaries and properties match. Check captions, tracks, names and media.") }
                    }.buttonStyle(.plain)
                }
            }
        }.disabled(session.busy)
    }

    private func attach(_ value:String) {
        initialScript = value
        showAttachment = true
    }

    private var composer:some View {
        VStack(alignment:.leading,spacing:7) {
            if session.referenceInsert == nil && !session.references.isEmpty && !session.input.contains("@【") {
                HStack(spacing:5) {
                    Image(systemName:"at").font(.system(size:11,weight:.medium))
                    Text(contextName).lineLimit(1).truncationMode(.middle)
                    Button { session.clearReferences() } label: {
                        Image(systemName:"xmark").font(.system(size:10,weight:.medium)).frame(width:22,height:22)
                    }.buttonStyle(.plain).help(ui("取消引用","Clear references")).disabled(session.busy)
                }.font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.text)
                    .padding(.leading,7).padding(.trailing,1).background(Theme.button,in:RoundedRectangle(cornerRadius:6))
                    .help(session.references.map(\.name).joined(separator:"\n"))
            }
            if let file = session.attachment {
                HStack(spacing:6) {
                    Image(systemName:"doc.text")
                    Text(ui("参考文本 · \(file.reference.text.count) 字","Reference · \(file.reference.text.count) chars"))
                    Spacer()
                    Button { session.attachment = nil } label: { Image(systemName:"xmark").frame(width:24,height:24) }
                        .buttonStyle(.plain).accessibilityLabel(ui("移除附件","Remove reference")).disabled(session.busy)
                }.font(.system(size: WorkspaceTokens.TypeSize.support,weight:.medium)).foregroundStyle(Theme.textDim)
            }
            ZStack(alignment:.topLeading) {
                if session.input.isEmpty {
                    Text(session.board == nil ? ui("描述剪辑需求，@ 引用素材","Describe an edit or @ media") :
                            ui("继续筛选、调整顺序或指定落点…","Refine, reorder or specify a time…"))
                        .font(.system(size: WorkspaceTokens.TypeSize.reading,weight:.regular)).foregroundStyle(Theme.textDim).padding(.top,1).lineLimit(1)
                        .allowsHitTesting(false)
                }
                AssistantComposer(value:$session.input,focused:$composing,height:$composerHeight,limit:compact ? 48:102,send:send,attach:attach,
                                  mentions:mentions,editor:model,session:session)
                    .frame(height:max(compact ? 24:34,min(compact ? 48:102,composerHeight)))
            }
            HStack(spacing:5) {
                IconButton(symbol:"at",size:26,help:ui("引用时间线片段或素材","Mention clips or media")) { modelsOpen = false; mentions.open() }
                    .background(MagicAnchor(key:"agent.mention"))
                IconButton(symbol:"paperclip",size:26,help:ui("参考文本 · 仅供识别","Attach a reference for transcription")) { mentions.close(); attach("") }
                    .disabled(session.busy)
                if session.input.count > 480 {
                    IconButton(symbol:"doc.text",size:24,help:ui("转为参考稿","Use as reference")) { attach(session.input) }
                }
                Button {
                    mentions.close()
                    modelsOpen.toggle()
                } label: {
                    HStack(spacing:4) {
                        Text(selectedModelName).lineLimit(1).truncationMode(.middle)
                        Image(systemName:"chevron.down").font(.system(size:9,weight:.semibold))
                    }
                    .font(.system(size:WorkspaceTokens.TypeSize.support,weight:.medium))
                    .frame(minHeight:26).padding(.horizontal,4).contentShape(Rectangle())
                    .foregroundStyle(modelsOpen ? Theme.text : Theme.textDim)
                }
                .buttonStyle(.plain).disabled(session.busy)
                .background(MagicAnchor(key:"agent.model"))
                .accessibilityLabel(ui("选择模型","Choose model"))
                .accessibilityValue(session.selectedModel?.title ?? ui("默认模型","Default model"))
                .help((session.selectedModel.map { $0.title + "\n" } ?? "") + ui("选择模型。指令和所选文字会发送至 \(session.agent.title)，参考稿默认留在本机。",
                         "Choose model. Prompts and scoped text go to \(session.agent.title). Attached scripts stay local by default."))
                Spacer(minLength:0)
                AgentPlayhead(clock:model.clock,fps:model.project.fps,narrow:narrow).padding(.trailing,4)
                if session.busy {
                    Button { session.cancel() } label: {
                        Image(systemName:"stop.fill").foregroundStyle(Theme.onText).frame(width:30,height:30).background(Theme.text,in:Circle())
                    }.buttonStyle(.plain).disabled(!session.canStop).help(ui("停止生成","Stop")).accessibilityLabel(ui("停止生成","Stop"))
                } else {
                    Button { send() } label: {
                        Image(systemName:"arrow.up").font(.system(size:15,weight:.semibold))
                            .foregroundStyle(hasText ? Theme.onText : Theme.textDim)
                            .frame(width:30,height:30).background(hasText ? Theme.text : Theme.button,in:Circle())
                    }.buttonStyle(.plain).disabled(!hasText || checking)
                        .accessibilityLabel(ui("发送指令","Send request")).help(ui("回车发送，Shift 回车换行","Return to send, Shift-Return for a new line"))
                }
            }.font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim).frame(height:30)
        }
        .padding(.horizontal,11).padding(.top,11).padding(.bottom,8)
        .background(Theme.well,in:RoundedRectangle(cornerRadius:15,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:15,style:.continuous).strokeBorder(Theme.ink.opacity(composing ? 0.36 : 0.13)))
        .animation(WorkspaceMotion.control(composing),value:composing)
        .padding(.horizontal,11).padding(.top,8).padding(.bottom,compact ? 8 : 11)
        .sheet(isPresented:$showAttachment) {
            CaptionRecognitionSheet(model:model,draftText:initialScript) { ref in
                session.attach(ref,on:model)
                if session.input == initialScript || session.input.isEmpty {
                    insert(ui("请根据附件重新识别字幕。","Transcribe using the attached reference."))
                }
                initialScript = ""
            }
        }
    }

    private func perform(_ action: () throws -> Void) {
        session.problem = nil
        do { try action() } catch { session.problem = InterviewSession.message(error) }
    }
    private func seconds(_ d: Double) -> String { String(format:ui("%.1f 秒","%.1fs"),d) }
    private func insert(_ text: String) { session.input = text; mentions.focusInput() }
    private func send() {
        guard !session.busy, hasText, !checking,
              (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
        if mentions.query != nil {
            if let picked = mentions.rows.first(where:{ $0.id == mentions.cursor }) { mentions.accept(picked) }
            return
        }
        if session.input.utf8.count > 16000 { attach(session.input);return }
        session.send(session.input,on:model)
        if session.input.isEmpty { mentions.returnToEditor() }
    }
}

private struct DeliverySizes:PreferenceKey {
    static let defaultValue: [String:CGFloat] = [:]
    static func reduce(value:inout [String:CGFloat],nextValue:()->[String:CGFloat]) {
        value.merge(nextValue(),uniquingKeysWith:{ _,new in new })
    }
}

/// Historical cards retain their original media ranges for manual placement.
/// Resuming a plan for the agent additionally requires current evidence.
private struct EarlierDelivery:View {
    let model:EditorModel
    let owner:UUID
    let delivery:AgentDelivery
    let canRecall:Bool
    let recall:()->Void
    @State private var expanded = false
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            Button { expanded.toggle() } label: {
                HStack(spacing:7) {
                    Image(systemName:"rectangle.stack")
                    let n = delivery.rows.count
                    Text(ui("\(n) 个片段",n == 1 ? "1 clip" : "\(n) clips"))
                    Spacer()
                    Image(systemName:expanded ? "chevron.up" : "chevron.down").font(.system(size:10))
                }.contentShape(Rectangle())
            }.font(.system(size: WorkspaceTokens.TypeSize.support,weight:.semibold)).buttonStyle(.plain)
            ForEach(delivery.rows.prefix(expanded ? delivery.rows.count : 1)) { row in
                HStack(alignment:.firstTextBaseline,spacing:8) {
                    Image(systemName:"circle.grid.2x2.fill").font(.system(size:10)).foregroundStyle(Theme.textDim)
                    Text(InterviewEvidence.clock(delivery.time.seconds(row.frames.first?.lowerBound ?? 0)))
                        .font(Theme.mono(10)).foregroundStyle(Theme.textDim)
                    Text(verbatim:row.text).font(.system(size: WorkspaceTokens.TypeSize.control)).lineSpacing(3)
                        .lineLimit(expanded ? nil : 2)
                        .frame(maxWidth:.infinity,alignment:.leading)
                }
                .padding(.vertical,4)
                .overlay { ContentDragHandle(model:model,origin:.delivery(owner,row.id)) }
                .help(ui("拖到时间线，可重复使用","Drag to the timeline as often as needed"))
                .accessibilityAction(named:ui("加入时间线","Add to timeline")) {
                    model.interview.insert([row.id],on:model,at:model.project.duration,delivery:owner)
                }
            }
            if expanded {
                HStack(spacing:8) {
                    if model.interview.canUndoCopy(owner,on:model) {
                        Button(ui("撤销","Undo")) { model.interview.undoPlacement(on:model,delivery:owner) }
                    } else if canRecall {
                        Button(ui("继续编辑","Continue editing"),action:recall)
                    }
                    Spacer(minLength:0)
                    Button {
                        model.interview.insert(delivery.rows.map(\.id),on:model,at:model.project.duration,delivery:owner)
                    } label: {
                        Label(delivery.rows.count == 1 ? ui("加入时间线","Add to timeline") : ui("全部加入时间线","Add all to timeline"),
                              systemImage:"plus").foregroundStyle(Theme.text)
                    }
                }.buttonStyle(.plain).font(.system(size: WorkspaceTokens.TypeSize.support,weight:.medium))
                    .foregroundStyle(Theme.chip).lineLimit(1)
            }
        }.padding(12).background(Theme.raised,in:RoundedRectangle(cornerRadius:11))
        .overlay(RoundedRectangle(cornerRadius:11).strokeBorder(Theme.ink.opacity(0.09)).allowsHitTesting(false))
    }
}

private struct AssistantProgress:View {
    @ObservedObject var model:EditorModel
    @ObservedObject var session:InterviewSession
    @ObservedObject var translation:CaptionTranslation
    var body:some View {
        Text(model.captionRecognitionActive ? model.captionRecognitionMessage : translation.active && !translation.message.isEmpty ? translation.message : session.step)
            .font(.system(size: WorkspaceTokens.TypeSize.control)).lineSpacing(3).accessibilityLabel(ui("当前任务","Current task"))
    }
}
