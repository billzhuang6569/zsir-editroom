import SwiftUI
import AppKit
import WebKit
import UniformTypeIdentifiers
import Combine

struct ContentWorkspace: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var session: ContentSession
    @ObservedObject private var transcripts = Transcripts.shared
    @FocusState private var finding: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var source: MediaAsset? { model.project.asset(session.document.assetID) }
    private var doc: ContentDocument { session.document }
    private var firstMarks: [String] {
        guard let first = session.selection?.first else { return [] }
        return doc.words.first(where: { $0.id == first })?.marks ?? []
    }

    static func stamp(_ seconds: Double) -> String {
        let n = Int(max(0, seconds))
        return String(format: "%02d:%02d:%02d", n / 3600, n / 60 % 60, n % 60)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            CaptionCoverageStrip(model:model,source:doc.assetID,showsReview:true,showsStatus:true,content:doc)
                .padding(.horizontal,14)
            if doc.words.isEmpty { empty }
            else {
                toolbar
                if doc.partialSource && source == nil {
                    Text(ui("仅含已识别片段","Only recognized sections are shown"))
                        .font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim)
                        .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,12).padding(.top,4)
                }
                if doc.partialSource, let asset = source {
                    HStack {
                        Text(ui("仅已转写区间","Transcribed ranges only")).foregroundStyle(Theme.textDim)
                        Spacer()
                        let state = transcripts.state(for: asset.url,audioStreamID:asset.audioStreamID)
                        if state == .working || state == .waiting { Text(ui("正在转写…","Transcribing…")) }
                        else if Transcripts.available && state != .ready {
                            Button(ui("本机转写完整素材","Transcribe entire source on this Mac")) { transcripts.make(asset.url, soon: true,audioStreamID:asset.audioStreamID) }
                        }
                    }.font(.system(size: WorkspaceTokens.TypeSize.micro)).padding(.horizontal, 16).padding(.top, 6)
                }
                if session.search { searchBar }
                ContentEditor(model: model, session: session).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay {
                        if session.selection != nil && !session.shelfOpen {
                            ContentSelectionTools(model:model,floating:session.floating)
                        }
                    }
                if let s = session.selection { chip(s) }
                footer
            }
            if !session.message.isEmpty {
                HStack {
                    Text(UIStrings.notice(session.message)).font(.system(size: WorkspaceTokens.TypeSize.micro)).foregroundStyle(Theme.text)
                    Spacer()
                    button("xmark", ui("关闭","Close")) { session.message = "" }
                }.padding(.horizontal, 14).background(Theme.raised)
            }
        }
        .background { Theme.panel.contentShape(Rectangle()).onTapGesture { session.clearSelection() } }
        .overlay(alignment:.topTrailing) {
            if session.shelfOpen {
                ContentShelfPanel(model:model,items:model.contentShelf,floating:session.floating)
                    .padding(.horizontal,10).padding(.top,40).padding(.bottom,6)
                    .transition(reduceMotion ? .identity : .opacity)
            }
        }
        .animation(reduceMotion ? nil : WorkspaceMotion.panel,value:session.shelfOpen)
        .onAppear { model.refreshContent() }
        .onDisappear { session.stop(); session.shelfOpen = false }
        .onChange(of: model.mediaSelection) { _, _ in
            // Accepting the currently skimmed source shouldn't reload a long
            // transcript under the pointer or discard its highlighted word.
            if !session.pinned && model.sourceReviewID == nil { model.refreshContent() }
        }
        .onChange(of: model.sourceReviewID) { _, _ in if !session.pinned { model.refreshContent() } }
        // Library-only changes (including sorting the shelf) don't reflow
        // the document or reset the current search result and scroll position.
        .onChange(of: model.cutStamp) { _, _ in model.refreshContent() }
        .onReceive(transcripts.$states.dropFirst().debounce(for: .milliseconds(180), scheduler: RunLoop.main)) { _ in model.refreshContent() }
        .onChange(of: session.search) { _, visible in
            if visible {
                session.clearSelection()
                session.shelfOpen = false
                finding = true
            } else {
                session.query = ""
                session.matches = 0
                session.matchIndex = 0
            }
        }
        .onChange(of:session.shelfOpen) { _, open in if open { finding = false } }
        .onChange(of: model.agentPanelOpen) { _, open in
            if open { session.stop(); session.shelfOpen = false }
        }
        .onChange(of: model.selection) { _, ids in
            if !session.pinned, let t = model.project.clips.filter({ ids.contains($0.id) }).map(\.start).min() {
                model.jumpContent(to: t)
            }
        }
    }

    private func button(_ icon: String, _ title: String, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 13, weight: .medium))
                .foregroundStyle(on ? Theme.accent : Theme.chip)
                .frame(width: 26, height: 27)
                .background(on ? Theme.button : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
    }

    private func pick(_ id: UUID?) {
        session.pinned = false
        model.leaveSource()
        model.clearMediaPicks()
        if let id { model.mediaSelection = [id]; model.focusArea(.media) }
        model.inspectorSection = .content
        model.refreshContent()
    }

    private var header: some View {
        HStack(spacing: 4) {
            Menu {
                Button(ui("当前剪辑线","Current timeline")) { pick(nil) }
                Divider()
                ForEach(model.project.assets.filter { $0.kind != .image }) { asset in
                    Button(asset.name) { pick(asset.id) }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: source == nil ? "timeline.selection" : (source?.kind == .audio ? "waveform" : "film"))
                        .foregroundStyle(Theme.textDim)
                    Text(source?.name ?? ui("剪辑线 · \(model.timelineTitle)","Timeline · \(model.timelineTitle)")).lineLimit(1).truncationMode(.middle)
                        .font(.system(size: WorkspaceTokens.TypeSize.control, weight: .semibold))
                    Image(systemName: "chevron.down").font(.system(size: 10)).foregroundStyle(Theme.textDim)
                }
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            ContentShelfButton(model:model,count:model.contentShelf.count,open:session.shelfOpen)
            pin.disabled(!session.pinned && doc.words.isEmpty)
            button("magnifyingglass", ui("搜索文稿","Find in transcript"), on: session.search) { session.search.toggle() }.disabled(doc.words.isEmpty)
            Menu {
                Button(ui("复制 Markdown","Copy Markdown")) { markdown(save: false) }.disabled(doc.words.isEmpty)
                Button(ui("导出 Markdown…","Export Markdown…")) { markdown(save: true) }.disabled(doc.words.isEmpty)
                Divider()
                Button(ui("增大字号","Increase text size")) { session.fontSize = min(22, session.fontSize + 1) }
                Button(ui("减小字号","Decrease text size")) { session.fontSize = max(12, session.fontSize - 1) }
                Button(ui("恢复默认字号","Reset text size")) { session.fontSize = 15 }
            } label: { Image(systemName: "ellipsis").frame(width: 24, height: 26) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }.padding(.horizontal, 14).padding(.top, 7).padding(.bottom, 3)
    }

    private var pin: some View {
        let title = source?.name ?? model.timelineTitle
        let hint = session.pinned
            ? ui("已固定「\(title)」。点按后，文稿将跟随素材选择。","Showing “\(title)”. Click to follow the selected media again.")
            : ui("固定「\(title)」，切换素材时继续显示这份文稿。","Keep “\(title)” visible when selecting other media.")
        return Button {
            session.pinned.toggle()
            if !session.pinned { model.refreshContent() }
        } label: {
            HStack(spacing:3) {
                Image(systemName:session.pinned ? "pin.fill" : "pin").font(.system(size:13,weight:.medium))
                if session.pinned { Text(ui("已固定","Pinned")).font(.system(size: WorkspaceTokens.TypeSize.micro,weight:.medium)) }
            }
            .fixedSize().padding(.horizontal,session.pinned ? 6 : 0)
            .frame(minWidth:26,minHeight:27)
            .foregroundStyle(session.pinned ? Theme.accent : Theme.chip)
            .background(session.pinned ? Theme.accent.opacity(0.11) : .clear,in:RoundedRectangle(cornerRadius:6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(hint)
        .accessibilityLabel(session.pinned ? ui("取消固定文稿","Unpin transcript") : ui("固定当前文稿","Pin transcript"))
        .accessibilityHint(hint)
    }

    private func markdown(save: Bool) {
        let name = source?.name ?? model.timelineTitle
        session.webView?.evaluateJavaScript("contentEditor.markdown()") { value, _ in
            guard let string = value as? String else { session.message = ui("文稿尚未载入","Transcript not loaded"); return }
            if save {
                let panel = NSSavePanel()
                panel.nameFieldStringValue = name + ".md"
                if panel.runModal() == .OK, let url = panel.url {
                    do { try string.write(to: url, atomically: true, encoding: .utf8) }
                    catch { session.message = error.localizedDescription }
                }
            } else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(string, forType: .string)
                session.message = ui("已复制 Markdown","Markdown copied")
            }
        }
    }

    private var toolbar: some View {
        let marks = firstMarks
        return HStack(spacing: 2) {
            Menu {
                Button(ui("正文","Body")) { model.formatContent("paragraph") }
                ForEach(1...3, id: \.self) { n in Button(ui("标题 \(n)","Heading \(n)")) { model.formatContent("h\(n)") } }
                Divider()
                Button(ui("清除格式","Clear formatting")) { model.formatContent("clear") }
            } label: {
                Text(marks.first(where: { ["h1","h2","h3"].contains($0) })?.uppercased() ?? ui("正文","Body"))
                    .font(.system(size: WorkspaceTokens.TypeSize.support))
            }.menuStyle(.borderlessButton).fixedSize()
                .help(ui("点正文放置光标，回车分段，Shift + 回车换行。","Click in the transcript. Return starts a paragraph. Shift-Return adds a line break."))
            Divider().frame(height: 14).padding(.horizontal, 3)
            button("bold", ui("加粗","Bold"), on: marks.contains("bold")) { model.formatContent("bold") }
            button("italic", ui("斜体","Italic"), on: marks.contains("italic")) { model.formatContent("italic") }
            button("strikethrough", ui("删除线","Strikethrough"), on: marks.contains("strike")) { model.formatContent("strike") }
            button("highlighter", ui("高亮","Highlight"), on: marks.contains("highlight")) { model.formatContent("highlight") }
            Divider().frame(height: 14).padding(.horizontal, 3)
            button("list.bullet", ui("列表","List"), on: marks.contains("list")) { model.formatContent(marks.contains("list") ? "paragraph" : "list") }
            button("text.quote", ui("引用","Quote"), on: marks.contains("quote")) { model.formatContent(marks.contains("quote") ? "paragraph" : "quote") }
            Spacer(minLength: 0)
            button("arrow.uturn.backward", ui("撤销上一步工程操作","Undo last project edit")) { model.undo() }.disabled(!model.canUndo)
        }
        .padding(.bottom, 6).overlay(alignment: .bottom) { Rectangle().fill(Theme.stroke).frame(height: 1) }
        .padding(.horizontal, 14)
    }

    private var searchBar: some View {
        HStack(spacing:2) {
            HStack(spacing:6) {
                Image(systemName:"magnifyingglass").foregroundStyle(Theme.textDim)
                TextField(ui("搜索文稿","Find in transcript"),text:$session.query)
                    .textFieldStyle(.plain).focused($finding)
                    .onSubmit { session.findNext(NSEvent.modifierFlags.contains(.shift) ? -1 : 1) }
                    .onExitCommand { session.search = false }
                if !session.query.isEmpty {
                    Text(session.matches == 0 ? ui("无结果","No match") : "\(session.matchIndex)/\(session.matches)")
                        .font(.system(size: WorkspaceTokens.TypeSize.micro)).monospacedDigit().foregroundStyle(Theme.textDim).fixedSize()
                    Button { session.query = ""; finding = true } label: {
                        Image(systemName:"xmark.circle.fill").foregroundStyle(Theme.textDim)
                            .frame(width:16,height:22).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(ui("清除搜索","Clear search")).accessibilityLabel(ui("清除搜索","Clear search"))
                }
            }
            .font(.system(size: WorkspaceTokens.TypeSize.control)).padding(.horizontal,8).frame(height:29)
            .background(Theme.bg,in:RoundedRectangle(cornerRadius:7))
            .overlay(RoundedRectangle(cornerRadius:7).stroke(finding ? Theme.accent.opacity(0.85) : Theme.ink.opacity(0.16)).allowsHitTesting(false))
            .padding(.trailing,4)
            button("chevron.up",ui("上一个结果","Previous match")) { session.findNext(-1) }.disabled(session.matches < 2)
            button("chevron.down",ui("下一个结果","Next match")) { session.findNext(1) }.disabled(session.matches < 2)
            Divider().frame(height:14).padding(.horizontal,2)
            button("xmark",ui("收起搜索","Close search")) { session.search = false }
        }
        .padding(.leading,9).padding(.trailing,5).padding(.vertical,8)
        .background(Theme.raised,in:RoundedRectangle(cornerRadius:10))
        .overlay(RoundedRectangle(cornerRadius:10).stroke(Theme.ink.opacity(0.12)).allowsHitTesting(false))
        .shadow(color:.black.opacity(0.14),radius:5,y:2)
        .padding(.horizontal,12).padding(.top,8).padding(.bottom,2)
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "doc.text").font(.system(size: 26)).foregroundStyle(Theme.textDim)
            if let a = source {
                if a.kind == .image || (a.kind == .video && !a.hasAudio) { Text(ui("这份素材没有声音","This source has no audio")) }
                else if model.media.looksOffline(a) { Text(ui("请先重新链接素材","Relink the source to continue")) }
                else {
                    let status = transcripts.state(for: a.url,audioStreamID:a.audioStreamID)
                    if status == .working || status == .waiting { ProgressView(); Text(ui("正在转写素材…","Transcribing source…")) }
                    else if status == .ready { Text(ui("未识别到口播","No speech detected")) }
                    else if !Transcripts.available || status == .unsupported { Text(ui("此设备暂不支持当前语言的本地转写","On-device transcription is unavailable for this language")) }
                    else {
                        Text(status == .failed ? ui("本地转写失败","On-device transcription failed") : ui("这份素材还没有文稿","No transcript for this source yet"))
                        Button(ui("在本机转写","Transcribe on this Mac")) { transcripts.make(a.url, soon: true,audioStreamID:a.audioStreamID) }
                    }
                }
                Button(ui("查看剪辑线文稿","View timeline transcript")) { pick(nil) }
            } else {
                Text(model.project.mixTargets.isEmpty ? ui("请选择有声音的素材","Select a source with audio") : ui("剪辑线还没有可用文稿","No timeline transcript yet"))
                if model.captionRecognitionActive { ProgressView(value: model.captionRecognitionProgress) }
                else if !model.project.mixTargets.isEmpty {
                    Button(ui("前往字幕识别","Go to captions")) { model.focusCaptions() }
                }
            }
            Spacer()
        }.font(.system(size: WorkspaceTokens.TypeSize.control)).frame(maxWidth: .infinity)
    }

    @AppStorage("magicEnabled") private var assistantEnabled = true

    private func chip(_ s: ContentSelection) -> some View {
        let duration = String(format: ui("%.1f 秒","%.1f s"), s.length)
        return HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "circle.grid.2x2.fill").font(.system(size: 11)).foregroundStyle(Theme.textDim)
                VStack(alignment: .leading, spacing: 4) {
                    Text(s.text).font(.system(size: WorkspaceTokens.TypeSize.control, weight: .medium)).lineLimit(1)
                    ViewThatFits(in: .horizontal) {
                        Text(duration + ui(" · 拖到时间线"," · Drag to timeline")).fixedSize()
                        Text(duration + ui(" · 拖动"," · Drag")).fixedSize()
                        Text(duration)
                    }.font(.system(size: WorkspaceTokens.TypeSize.micro)).monospacedDigit().foregroundStyle(Theme.textDim).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint(ui("拖动卡片，把选段放到时间线上","Drag the card to place this clip on the timeline"))
            .allowsHitTesting(false)
            button(session.auditioning ? "stop.fill" : "play.fill", ui("试听选段","Audition selection"), on: session.auditioning) { session.audition(model) }
                .anchorPreference(key: ChipActions.self, value: .bounds) { ["play": $0] }
            if assistantEnabled {
                button("sparkles", ui("添加到 Agent 片段列表","Add to Agent clips")) {
                    do {
                        try model.interview.collect(s, on:model)
                        model.showAgentPanel(true)
                    } catch { session.message = InterviewSession.message(error) }
                }.anchorPreference(key: ChipActions.self, value: .bounds) { ["draft": $0] }
            }
            Button { model.insertContent(s, at: model.project.duration) } label: {
                Label(ui("追加","Append"), systemImage: "plus").font(.system(size: WorkspaceTokens.TypeSize.support, weight: .semibold))
                    .foregroundStyle(Theme.onText).padding(.horizontal, 11).frame(height: 28)
                    .background(Theme.text, in: Capsule())
            }.buttonStyle(.plain).help(ui("追加到剪辑线末尾","Append to timeline"))
                .anchorPreference(key: ChipActions.self, value: .bounds) { ["append": $0] }
        }
        .padding(10)
        .backgroundPreferenceValue(ChipActions.self) { anchors in
            GeometryReader { geo in
                ContentDragHandle(model: model, origin: .selection(s), actions: anchors.mapValues { geo[$0] })
                    .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .background(Theme.button, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.stroke).allowsHitTesting(false))
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private var footer: some View {
        HStack(spacing: 7) {
            Text(ui("\(doc.words.reduce(0) { $0 + $1.text.count }) 字","\(doc.words.reduce(0) { $0 + $1.text.count }) characters"))
            Text(Self.stamp(source?.duration ?? model.project.duration)).monospacedDigit()
            Spacer()
            Button { session.following.toggle() } label: {
                Label(ui("跟随","Follow"), systemImage: "location" + (session.following ? ".fill" : ""))
                    .foregroundStyle(session.following ? Theme.text : Theme.textDim)
            }.buttonStyle(.plain).help(ui("播放时自动滚动到正在说的那句话","Scroll to the current words during playback"))
        }.font(.system(size: WorkspaceTokens.TypeSize.micro)).foregroundStyle(Theme.textDim)
            .padding(.horizontal, 16).frame(height: 33)
            .overlay(alignment: .top) { Rectangle().fill(Theme.stroke).frame(height: 1) }
    }
}


struct ChipActions: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, b in b }
    }
}
