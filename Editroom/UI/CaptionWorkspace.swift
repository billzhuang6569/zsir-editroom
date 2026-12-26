import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct CaptionTrackChooser:View {
    @ObservedObject var model:EditorModel
    var body:some View {
        if let track = model.currentCaptionTrack {
            let tracks = model.project.captionTracks
            let n = (tracks.firstIndex(where:{$0.id == track.id}) ?? 0)+1
            HStack(spacing:4) {
                Menu {
                    ForEach(Array(tracks.enumerated()),id:\.element.id) { index,t in
                        Button { NSApp.keyWindow?.makeFirstResponder(nil);model.selectCaptionTrack(t.id) } label:{
                            if t.id == track.id { Label("C\(index+1)  \(t.name)",systemImage:"checkmark") }
                            else { Text("C\(index+1)  \(t.name)") }
                        }
                    }
                    Divider()
                    CaptionTrackActions(model:model,track:track)
                } label:{
                    Text("C\(n)  \(track.name)").lineLimit(1).truncationMode(.middle)
                        .font(.system(size: WorkspaceTokens.TypeSize.support,weight:.medium)).foregroundStyle(Theme.text)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .controlSize(.small).fixedSize(horizontal:false,vertical:true).frame(maxWidth:152)
                .help(ui("切换和管理字幕轨","Select or manage caption tracks"))
                IconButton(symbol:track.locked ? "lock.fill" : "lock.open",active:track.locked,size:28,
                           help:track.locked ? ui("解锁当前轨","Unlock current track") : ui("锁定当前轨","Lock current track")) {
                    model.toggleCaptionLock(track.id)
                }
            }
        }
    }
}

struct CaptionInspectorContent:View {
    @ObservedObject var model:EditorModel
    @ObservedObject var job:CaptionTranslation
    @StateObject private var reading = CaptionReading()
    @State private var query = ""
    @State private var replacement = ""
    @State private var replacing = false
    @State private var selectionOnly = false
    @State private var cursor = 0
    @State private var translation:String?
    @State private var confirmTranslation = false
    @State private var updateTarget:UUID?
    @FocusState private var finding:Bool
    private var busy:Bool { model.captionRecognitionActive || job.active }
    let sourceID:UUID?
    private var selected:Set<String> { sourceID == nil ? model.captionSelection : model.sourceCaptionSelection }
    private var readOnly:Bool { sourceID == nil && model.captionReadOnly }
    init(model:EditorModel,sourceID:UUID? = nil) { self.model = model; self.sourceID = sourceID; job = model.translation }
    private func beginTranslation(_ language:String,_ id:UUID? = nil) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        updateTarget = id;translation = language;confirmTranslation = true
    }
    private var languageMenu:some View {
        Menu {
            if model.canFillSourceCaptions {
                Button(ui("从素材字幕补齐","Fill from Source Captions")) { model.fillSourceCaptions() }
            }
            Button(ui("识别中英混说…","Recognize Chinese & English…")) { model.showRecognitionSetup = true }
            Divider()
            Button(ui("中文译英文 · 新建字幕轨…","Chinese to English · New Track…")) { beginTranslation("en") }
            Button(ui("英文译中文 · 新建字幕轨…","English to Chinese · New Track…")) { beginTranslation("zh") }
            ForEach(model.project.captionTracks.filter{$0.role == .translation}) { t in
                Button(ui("更新「\(t.name)」受影响的译文…","Update changed lines in \(t.name)…")) {
                    beginTranslation(t.language ?? "en",t.id)
                }.disabled(t.locked)
            }
        } label:{
            Image(systemName:"character.bubble").font(.system(size:WorkspaceTokens.TypeSize.control,weight:.medium)).frame(width:28,height:28)
                .contentShape(Rectangle())
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(ui("中英文 · 混说识别与翻译","Chinese & English recognition and translation"))
            .accessibilityLabel(ui("中英文","Languages"))
            .disabled(busy)
    }
    private var search:some View {
        HStack(spacing:3) {
            HStack(spacing:6) {
                Image(systemName:"magnifyingglass").font(.system(size:12))
                TextField(ui("搜索字幕","Find captions"),text:$query)
                    .textFieldStyle(.plain).focused($finding).frame(minWidth:44)
                    .onSubmit { go(1) }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName:"xmark.circle.fill") }
                        .buttonStyle(.plain).help(ui("清空","Clear"))
                }
            }
            .font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim)
            .padding(.horizontal,8).frame(height:28)
            .background(Theme.field,in:RoundedRectangle(cornerRadius:WorkspaceTokens.Radius.field))
            .overlay(RoundedRectangle(cornerRadius:WorkspaceTokens.Radius.field).strokeBorder(finding ? Color(hex:Theme.p.focus) : Theme.stroke))
            .padding(.trailing,3)
            if !busy && (sourceID != nil || model.currentCaptionTrack?.role == .original) {
                CaptionReviewAccess(model:model,source:sourceID)
            }
            if sourceID == nil { languageMenu }
            IconButton(symbol:"arrow.left.arrow.right",active:replacing,size:28,help:ui("查找与替换","Find & Replace")) {
                withAnimation(WorkspaceMotion.panel) { replacing.toggle() }
                if replacing { finding = true }
            }
            IconButton(symbol:"arrow.clockwise",size:28,help:ui("重新识别","Recognize again")) { model.presentRecognition(sourceID.map(RecognitionScope.source) ?? .timeline) }
                .disabled(busy || (sourceID == nil && model.project.captions?.locked == true))
                .contextMenu {
                    if sourceID == nil, let p = model.project.previousCaptions {
                        Button(ui("恢复上次识别","Restore previous recognition")) { model.restorePreviousCaptions() }
                            .disabled(busy || !model.project.canRestore(p))
                    }
                }
        }
    }
    private var matches:[CaptionBlock] {
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        if term.isEmpty { return model.inspectorRows(sourceID) }
        return model.inspectorRows(sourceID).filter { $0.text.localizedCaseInsensitiveContains(term) }
    }
    private func go(_ step:Int) {
        let items = matches
        guard !items.isEmpty else { return }
        cursor = (cursor+step+items.count)%items.count
        reading.jump?(items[cursor].id,false)
    }
    private func replaceBar(_ rows:[CaptionBlock]) -> some View {
        let targets = selectionOnly ? rows.filter { selected.contains($0.id) } : rows
        let enable = !readOnly && !query.trimmingCharacters(in:.whitespaces).isEmpty && !targets.isEmpty
        return VStack(spacing:6) {
            HStack(spacing:4) {
                TextField(ui("替换为","Replace with"),text:$replacement).textFieldStyle(.plain)
                    .padding(.horizontal,8).frame(height:28).background(Theme.field,in:RoundedRectangle(cornerRadius:6))
                IconButton(symbol:"chevron.up",size:24,help:ui("上一条","Previous")) { go(-1) }
                IconButton(symbol:"chevron.down",size:24,help:ui("下一条","Next")) { go(1) }
            }
            HStack(spacing:9) {
                Toggle(ui("仅所选","Selected"),isOn:$selectionOnly).toggleStyle(.checkbox)
                Spacer()
                Button(ui("替换","Replace")) {
                    if let b = targets.first(where:{selected.contains($0.id)}) ?? targets.first {
                        model.replaceCaptionText(query,with:replacement,in:[b.id],source:sourceID)
                    }
                }.disabled(!enable)
                Button(ui("全部替换 \(targets.count) 条","Replace All (\(targets.count))")) {
                    model.replaceCaptionText(query,with:replacement,in:Set(targets.map(\.id)),source:sourceID)
                }.disabled(!enable)
            }.controlSize(.small)
        }.font(.system(size: WorkspaceTokens.TypeSize.micro)).transition(.opacity)
    }
    var body:some View {
        let matches = matches
        let list = query.isEmpty || reading.editing == nil ? matches : model.inspectorRows(sourceID).filter { $0.text.localizedCaseInsensitiveContains(query) || $0.id == reading.editing }
        VStack(spacing:WorkspaceTokens.Space.tight) {
            search
            if replacing { replaceBar(matches) }
            CaptionStatusView(model:model,job:job)
            Hairline().padding(.horizontal,-12)
            if list.isEmpty {
                Spacer()
                Text(query.isEmpty ? ui("这条轨还没有字幕","No captions on this track") : ui("没有匹配的字幕","No matches"))
                    .foregroundStyle(Theme.textDim).font(.system(size: WorkspaceTokens.TypeSize.support))
                Spacer()
            } else {
                CaptionTable(model:model,rows:list,reading:reading,filtering:!query.isEmpty || finding,sourceID:sourceID)
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            Hairline().padding(.horizontal,-12)
            HStack(spacing:6) {
                let locked = readOnly ? ui("已锁定 · ","Locked · ") : ""
                Text(locked + ui("\(matches.count) 条","\(matches.count) cues")).monospacedDigit().lineLimit(1)
                Spacer(minLength:2)
                let back = reading.browsing || !query.isEmpty
                Button {
                    if back || !reading.follows {
                        finding = false; query = ""; reading.follows = true
                        DispatchQueue.main.async { reading.resume?() }
                    } else { reading.follows = false }
                } label:{
                    Label(back ? ui("回到当前","Current") : reading.follows ? ui("跟随播放","Following") : ui("开启跟随","Follow"),
                          systemImage:back ? "arrow.uturn.backward" : reading.follows ? "scope" : "pause.circle")
                        .frame(minHeight:24)
                }.buttonStyle(.plain)
                    .help(back ? ui("回到正在播放的字幕","Return to playing caption") :
                          reading.follows ? ui("关闭自动跟随","Turn off following") : ui("恢复自动跟随","Resume following"))
                IconButton(symbol:"text.aligncenter",active:reading.center && reading.follows,size:24,help:ui("居中跟随","Center current caption")) {
                    reading.center = !reading.center || !reading.follows
                    reading.follows = true;reading.resume?()
                }
            }.font(.system(size: WorkspaceTokens.TypeSize.micro,weight:.medium)).foregroundStyle(Theme.textDim).padding(.bottom,2)
        }
        .onChange(of:model.currentCaptionTrack?.id) { _,_ in query = ""; cursor = -1;reading.browsing = false }
        .onChange(of:query) { _,new in
            cursor = -1
            if new.isEmpty && !finding { DispatchQueue.main.async { reading.resume?() } }
        }
        .onChange(of:finding) { _,on in if !on && query.isEmpty && !reading.browsing { reading.resume?() } }
        .alert(ui("翻译原声字幕？","Translate original captions?"),isPresented:$confirmTranslation) {
            Button(ui("取消","Cancel"),role:.cancel) { translation = nil }
            Button(ui("继续翻译","Translate")) {
                if let lang = translation { job.start(model,language:lang,updating:updateTarget) }
            }
        } message:{
            let n = model.project.captions.map{model.blocks(on:$0.id).count} ?? 0
            Text(ui("本机 Codex CLI 会把需要翻译的原文发给所连接的模型。原轨共 \(n) 条。更新时保留手改译文，不发送音视频。",
                    "Codex CLI sends text to the connected model. The source has \(n) cues. Manual translations stay intact. No audio or video is sent."))
        }
    }
}

private struct CaptionComparisonView:View {
    @ObservedObject var model:EditorModel
    private func display(_ cues:[SpeechCue]) -> String {
        let lines = cues.filter { $0.hidden != true }.map(\.shown)
        return lines.isEmpty ? ui("不显示","No caption") : lines.joined(separator:" / ")
    }
    private func focus(_ item:CaptionDifference) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        model.inspectedCaptionDifference = item.id
        model.seek(to:item.time)
    }

    private func line(_ label:String,_ a:String,against b:String) -> Text {
        let lhs = Array(a),rhs = Array(b)
        var begin = zip(lhs,rhs).prefix(while:{ $0 == $1 }).count
        let suffix = zip(lhs.dropFirst(begin).reversed(),rhs.dropFirst(begin).reversed()).prefix(while:{ $0 == $1 }).count
        var end = lhs.count-suffix
        // An inserted decimal point should highlight the entire quantity.
        func latin(_ c:Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber || ".%+-".contains(c)) }
        while begin > 0 && latin(lhs[begin-1]) { begin -= 1 }
        while end < lhs.count && latin(lhs[end]) { end += 1 }
        return Text(label).foregroundColor(Theme.textDim) + Text(String(lhs[..<begin])) +
            Text(String(lhs[begin..<end])).bold().underline() + Text(String(lhs[end...]))
    }
    private func audition(_ item:CaptionDifference) {
        guard let clip = model.project.clip(item.clipID), let last = item.original.last else { return }
        let start = max(0,item.time-0.24)
        let end = min(clip.end,clip.start + clip.timelineSpan(from:clip.sourceStart,to:last.until)+0.3)
        guard end > start else { return }
        do { try model.auditionCut(model.project,range:start..<end,label:ui("对照原声","Check original audio"),id:nil) }
        catch { model.captionRecognitionMessage = InterviewSession.message(error) }
    }
    var body:some View {
        let items = model.pendingCaptionDifferences
        if let first = items.first {
            let index = items.firstIndex { $0.id == model.inspectedCaptionDifference }
            let item = index.map { items[$0] }
            let review = (item ?? first).origin
            let manual = review == .recognition
            VStack(alignment:.leading,spacing:6) {
                HStack(spacing:2) {
                    Button {
                        if item == nil { focus(first) } else { model.inspectedCaptionDifference = nil }
                    } label:{
                        HStack(spacing:5) {
                            Image(systemName:"text.badge.checkmark")
                            Text(manual ? ui("已保留手改 · \(items.count) 处待核对","Kept edits · \(items.count) to review") :
                                ui("参考文本 · \(items.count) 处待核对","Reference · \(items.count) to review"))
                            Image(systemName:item == nil ? "chevron.down" : "chevron.up").font(.system(size:10))
                            Spacer(minLength:0)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if let index, items.count > 1 {
                        Text("\(index+1)/\(items.count)").monospacedDigit().foregroundStyle(Theme.textDim)
                        IconButton(symbol:"chevron.left",size:24,help:ui("上一处差异","Previous difference")) {
                            focus(items[(index+items.count-1)%items.count])
                        }
                        IconButton(symbol:"chevron.right",size:24,help:ui("下一处差异","Next difference")) {
                            focus(items[(index+1)%items.count])
                        }
                    }
                }
                if let item {
                    let original = display(item.original)
                    let proposed = display(item.suggestion.suggested)
                    ScrollView {
                        VStack(alignment:.leading,spacing:5) {
                            line(manual ? ui("手改  ","Edited  ") : ui("识别  ","Heard  "),original,against:proposed)
                            line(manual ? ui("识别  ","New  ") : ui("参考  ","Reference  "),proposed,against:original)
                            if review == .number {
                                Text(ui("数字不同，请回听后手动校对。","Numbers differ. Listen before editing manually.")).foregroundStyle(Theme.alert)
                            } else if review == .meaning {
                                Text(ui("改字可能改变原意，请回听后手动校对。","This could change the meaning. Listen before editing manually.")).foregroundStyle(Theme.alert)
                            }
                        }.frame(maxWidth:.infinity, alignment:.leading).textSelection(.enabled)
                    }.frame(maxHeight:78).id(item.id)
                    HStack(spacing:6) {
                        Button { audition(item) } label:{
                            Label(CaptionTime.label(item.time,duration:model.project.duration),systemImage:"play.fill")
                        }.help(ui("回听原声","Listen to the original"))
                        Spacer(minLength:0)
                        Group {
                            Button(manual ? ui("保留手改","Keep edit") : ui("保留原文","Keep")) { model.resolveCaptionDifference(item,accept:false) }
                            if manual || review == .term {
                                Button(manual ? ui("采用识别","Use new") : ui("采用参考","Use spelling")) { model.resolveCaptionDifference(item,accept:true) }
                            }
                        }.disabled(model.captionReadOnly || model.project.clip(item.clipID).map { model.project.isLocked($0.trackID) } == true)
                    }.controlSize(.small)
                }
            }.font(.system(size: WorkspaceTokens.TypeSize.support)).padding(8).background(Theme.field,in:RoundedRectangle(cornerRadius:6))
        }
    }
}

struct CaptionStatusView:View {
    @ObservedObject var model:EditorModel
    @ObservedObject var job:CaptionTranslation
    var body:some View {
        let recognition = model.captionRecognitionActive
        let translating = job.active
        let message = recognition || job.message.isEmpty ? model.captionRecognitionMessage : job.message
        if !message.isEmpty || recognition || translating {
            HStack(spacing:8) {
                if recognition || translating { ProgressView().controlSize(.small) }
                Text(UIStrings.notice(message)).font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim).fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:0)
                if recognition || translating {
                    Button(ui("停止","Stop")) { if recognition { model.stopCaptionRecognition() } else { job.stop() } }
                        .controlSize(.small)
                } else {
                    if job.retryable { Button(ui("重试","Retry")) { job.retry(model) }.controlSize(.small) }
                    else if job.message.isEmpty && model.canRetryLocalRecognition {
                        Button(ui("重试","Retry")) { model.retryCaptionRecognition() }.controlSize(.small)
                    }
                    IconButton(symbol:"xmark",size:28,help:ui("关闭提示","Dismiss")) {
                        model.dismissRecognitionStatus();job.message = ""
                    }
                }
            }
        }
    }
}

struct CaptionRecognitionSheet:View {
    @ObservedObject var model:EditorModel
    var draftText:String = ""
    var attaching:((CaptionReference)->Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var reference = CaptionReference()
    @State private var error = ""
    @State private var service:CaptionService = .device
    @State private var hasStorage = false
    @State private var configured = false
    @State private var connect = false
    @State private var sendTerms = false
    @State private var useModel = false
    @State private var more = false
    @FocusState private var focused:Bool

    private var cloud:Bool { service != .device }
    private var editing:Bool { attaching == nil && (model.recognitionScope != .timeline || model.project.captions != nil) }
    private var canRestore:Bool {
        guard model.recognitionScope == .timeline,let prior = model.project.previousCaptions else { return false }
        return model.project.canRestore(prior)
    }
    private var trimmed:String { input.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var ready:Bool { input.count <= CaptionReference.maximum && reference.text == trimmed }
    private var title:String {
        attaching != nil ? ui("添加参考稿","Add a reference") :
            editing ? ui("重新识别字幕","Transcribe again") : ui("识别字幕","Transcribe audio")
    }
    private var locked:Bool {
        if attaching != nil { return trimmed.isEmpty }
        if case .source = model.recognitionScope { return model.captionRecognitionActive }
        return model.project.mixTargets.isEmpty || model.captionRecognitionActive || model.project.captions?.locked == true
    }

    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Text(title).font(.system(size:17,weight:.semibold))
                Spacer()
                if attaching == nil && canRestore {
                    Button(ui("恢复上次字幕","Restore previous captions")) {
                        model.restorePreviousCaptions(); dismiss()
                    }.controlSize(.small).disabled(model.captionRecognitionActive)
                }
            }
            VStack(alignment:.leading,spacing:8) {
                Picker(ui("识别方式","Transcription method"),selection:$service) {
                    ForEach(CaptionService.choices(hasStorage:hasStorage),id:\.self) { item in
                        Text(item.label).tag(item)
                    }
                }.pickerStyle(.segmented).labelsHidden().controlSize(.large)
                if attaching == nil {
                    Text(model.recognitionScope.label).font(.system(size: WorkspaceTokens.TypeSize.control,weight:.medium))
                }
                Text(service.explanation).font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim)
                    .fixedSize(horizontal:false,vertical:true)
            }
            editor
            if ready && !reference.terms.isEmpty { terms }
            if !error.isEmpty || input.count > CaptionReference.maximum {
                Text(input.count > CaptionReference.maximum ? tooLong : error).foregroundStyle(Theme.text)
            }
            DisclosureGroup(isExpanded:$more) {
                VStack(alignment:.leading,spacing:5) {
                    Toggle(ui("让 Codex 帮忙断句","Ask Codex to check line breaks"),isOn:$useModel)
                    Text(ui("最多发送 12 条字幕给 Codex，不发送音频。","Only up to 12 caption excerpts go to Codex. Audio stays private."))
                        .font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim).padding(.leading,20)
                        .fixedSize(horizontal:false,vertical:true)
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.top,6)
            } label:{
                Text(useModel ? ui("已启用 Codex 断句","Codex review on") : ui("更多选项","More options"))
                    .font(.system(size: WorkspaceTokens.TypeSize.support,weight:.medium)).foregroundStyle(useModel ? Theme.text : Theme.textDim)
            }
            Divider().overlay(Theme.stroke)
            footer
        }
        .font(.system(size: WorkspaceTokens.TypeSize.control)).foregroundStyle(Theme.text)
        .padding(22).frame(width:490).background(Theme.panel)
        .onAppear {
            if input.isEmpty && !draftText.isEmpty { input = draftText }
            refresh()
        }
        .onChange(of:service) { _,_ in sendTerms = false }
        .onChange(of:input) { _,_ in sendTerms = false;error = "" }
        .task(id:input) {
            guard input.count <= CaptionReference.maximum else { return }
            try? await Task.sleep(for:.milliseconds(200))
            guard !Task.isCancelled else { return }
            let value = input
            let info = await Task.detached(priority:.userInitiated){ CaptionReference(value) }.value
            if !Task.isCancelled && input == value { reference = info }
        }
        .sheet(isPresented:$connect,onDismiss:refresh) {
            VStack(alignment:.leading,spacing:14) {
                Text(ui("连接豆包","Connect Doubao")).font(.system(size:16,weight:.semibold))
                ZsirDoubaoSection { connect = false }
                HStack {
                    Spacer()
                    Button(ui("取消","Cancel")) { connect = false }.keyboardShortcut(.cancelAction)
                }
            }.padding(20).frame(width:440).background(Theme.panel)
        }
    }

    private var editor:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:6) {
                Text(ui("参考文本","Reference")).fontWeight(.semibold)
                if attaching == nil { Text(ui("选填","Optional")).font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim) }
                Spacer()
                Button(ui("导入文本…","Import text…"),action:loadText).controlSize(.small)
            }
            ZStack(alignment:.topLeading) {
                TextEditor(text:$input).scrollContentBackground(.hidden).font(.system(size: WorkspaceTokens.TypeSize.reading))
                    .focused($focused).accessibilityLabel(ui("参考文本","Reference text"))
                    .padding(8).frame(height:118)
                if input.isEmpty {
                    Text(ui("输入人名、品牌或术语，也可以粘贴整篇稿件","Enter names or terms, or paste your full script"))
                        .font(.system(size: WorkspaceTokens.TypeSize.reading)).foregroundStyle(Theme.textDim).padding(.horizontal,13).padding(.vertical,9)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }.background(Theme.field,in:RoundedRectangle(cornerRadius:7))
                .overlay(RoundedRectangle(cornerRadius:7).stroke(focused ? Theme.ink.opacity(0.45) : Theme.stroke))
                .animation(WorkspaceMotion.control(focused),value:focused)
        }
    }

    private var terms:some View {
        VStack(alignment:.leading,spacing:6) {
            Text(reference.isScript ? ui("稿件里的参考词","Terms from your script") : ui("参考词","Terms"))
                .font(.system(size: WorkspaceTokens.TypeSize.support,weight:.medium)).foregroundStyle(Theme.textDim)
            ScrollView(.horizontal,showsIndicators:true) {
                HStack(spacing:6) {
                    ForEach(reference.terms,id:\.self) { term in
                        Button {
                            sendTerms = false
                            reference.terms.removeAll{$0 == term}
                        } label:{
                            HStack(spacing:6) {
                                Text(term).lineLimit(1)
                                Image(systemName:"xmark").font(.system(size:9,weight:.medium)).foregroundStyle(Theme.textDim)
                            }.padding(.horizontal,8).frame(height:25).background(Theme.control,in:RoundedRectangle(cornerRadius:5))
                        }.buttonStyle(.plain).accessibilityLabel(ui("移除参考词 \(term)","Remove \(term)"))
                    }
                }
            }.frame(height:30)
            if cloud {
                Toggle(ui("将以上 \(reference.terms.count) 个参考词发给豆包","Send these \(reference.terms.count) terms to Doubao"),isOn:$sendTerms)
            }
        }
    }

    private var footer:some View {
        HStack(spacing:10) {
            if editing && (!cloud || configured) && !canRestore {
                Text(ui("已有字幕可逐处核对。","Review changes before replacing captions."))
                    .foregroundStyle(Theme.textDim).font(.system(size: WorkspaceTokens.TypeSize.support))
            }
            Spacer(minLength:4)
            Button(ui("取消","Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
            if cloud && !configured {
                Button(ui("连接豆包…","Connect Doubao…")) { connect = true }.keyboardShortcut(.defaultAction)
            } else {
                Button(attaching == nil ? ui("开始识别","Transcribe") : ui("添加","Attach")) {
                    var ref = reference
                    ref.service = service
                    ref.allowTerms = cloud && sendTerms && !ref.terms.isEmpty
                    ref.allowReview = useModel
                    if let attaching { attaching(ref) }
                    else { model.translation.message = "";model.startRecognition(scope:model.recognitionScope,reference:ref) }
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(!ready || locked)
            }
        }
    }
    private func refresh() {
        configured = doubaoAPIKeyStore.configured()
        hasStorage = DoubaoUploadSettings.endpoint != nil && !TestRuntime.silent
        if service == .bridge && !hasStorage { service = .device }
    }
    private var tooLong:String { ui("请将参考文本缩减到 20 万字以内。","Keep the reference under 200,000 characters.") }
    private func loadText() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText,.utf8PlainText]
        guard panel.runModal() == .OK,let url = panel.url else { return }
        do {
            let value = try String(contentsOf:url,encoding:.utf8)
            if value.count > CaptionReference.maximum { error = tooLong }
            else { input = value;error = "" }
        } catch { self.error = ui("请使用 UTF-8 编码的文本文件。","Choose a UTF-8 text file.") }
    }
}

/// Same editor, different clock. Source-local operations never offer to translate
/// or recognize a timeline that happens to be open underneath the viewer.
struct SourceCaptionWorkspace:View {
    @ObservedObject var model:EditorModel
    let asset:MediaAsset
    @ObservedObject private var transcripts = Transcripts.shared

    var body:some View {
        let (sheet,rows) = model.sourceSheet(asset)
        let status = transcripts.state(for:asset.url,audioStreamID:asset.audioStreamID)
        let waiting = status == .waiting || status == .working
        let silent = asset.kind == .image || (asset.kind == .video && !asset.hasAudio)
        HStack(spacing:6) {
            Image(systemName:asset.kind == .audio ? "waveform" : "film").foregroundStyle(Theme.textDim)
            Text(ui("素材 · ","Source · ")+asset.name).lineLimit(1).truncationMode(.middle)
                .font(.system(size: WorkspaceTokens.TypeSize.support,weight:.semibold))
                .help(ui("新剪入的片段沿用校对。时间线里已有的字幕可逐条或全部更新。","New placements use corrected text. Review updates on existing timelines."))
            Spacer(minLength:2)
            if let saved = model.project.sourceCaptions?[asset.id], saved.original != nil {
                Menu {
                    Button(ui("恢复识别原稿","Restore recognized text")) {
                        NSApp.keyWindow?.makeFirstResponder(nil); model.restoreSourceTranscript(asset.id)
                    }
                    if saved.cues.contains(where:{ $0.hidden == true }) {
                        Button(ui("显示全部字幕","Show all captions")) { model.revealSourceCaptions(asset.id) }
                    }
                } label:{ Image(systemName:"ellipsis.circle").frame(width:26,height:28) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(ui("素材字幕选项","Source caption options"))
            }
            Button { NSApp.keyWindow?.makeFirstResponder(nil); model.showTimelineCaptions() } label:{
                Label(ui("时间线","Timeline"),systemImage:"rectangle.split.3x1")
                    .font(.system(size: WorkspaceTokens.TypeSize.micro,weight:.medium)).frame(minHeight:24)
            }.buttonStyle(.plain).foregroundStyle(Theme.textDim)
                .help(ui("返回时间线字幕","Back to timeline captions"))
        }.frame(minHeight:28)
        CaptionCoverageStrip(model:model,source:asset.id,showsReview:rows.isEmpty)
        TranscriptReuseReview(model:model,asset:asset)
        if !rows.isEmpty {
            if sheet.partial {
                HStack {
                    Text(waiting ? ui("正在转写完整素材…","Transcribing full source…") : ui("仅显示已识别部分","Partial transcript"))
                    Spacer()
                    if !waiting && !model.media.looksOffline(asset) && Transcripts.available && status != .unsupported {
                        Button(ui("转写完整素材","Transcribe full source")) { transcripts.make(asset.url,soon:true,audioStreamID:asset.audioStreamID) }
                            .controlSize(.small)
                    }
                }.foregroundStyle(Theme.textDim).font(.system(size: WorkspaceTokens.TypeSize.support))
            }
            CaptionInspectorContent(model:model,sourceID:asset.id)
        } else {
            Spacer()
            VStack(spacing:12) {
                Image(systemName:"captions.bubble").font(.system(size:26))
                CaptionStatusView(model:model,job:model.translation)
                if !waiting && !silent && !model.media.looksOffline(asset) {
                    Button(ui("识别字幕…","Transcribe…")) { model.presentRecognition(.source(asset.id)) }
                        .disabled(model.captionRecognitionActive || model.translation.active)
                }
                if silent { Text(ui("这份素材没有声音","This source has no audio")) }
                else if !sheet.cues.isEmpty {
                    Text(ui("这份素材的字幕已全部隐藏","All source captions are hidden"))
                    Button(ui("显示全部字幕","Show all captions")) { model.revealSourceCaptions(asset.id) }
                } else if model.media.looksOffline(asset) { Text(ui("请先重新链接素材","Relink this source first")) }
                else if waiting { ProgressView().controlSize(.small);Text(ui("正在转写素材…","Transcribing source…")) }
                else if status == .ready { Text(ui("未识别到口播","No speech detected")) }
                else if !Transcripts.available || status == .unsupported { Text(ui("当前无法在本机转写","On-device transcription unavailable")) }
                else {
                    Text(status == .failed ? ui("转写失败，请重试","Transcription failed. Try again.") : ui("这份素材还没有字幕","No captions for this source"))

                }
            }.foregroundStyle(Theme.textDim).font(.system(size: WorkspaceTokens.TypeSize.control))
                .frame(maxWidth:.infinity).multilineTextAlignment(.center)
            Spacer()
        }
    }
}
