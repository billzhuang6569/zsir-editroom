import AppKit
import SwiftUI

/// The editor keeps focus while the list is up. IME candidate navigation
/// takes precedence over every shortcut, including Return and Escape.
@MainActor
final class AgentMentionController:ObservableObject {
    @Published private(set) var query:String?
    @Published private(set) var group = AgentReferenceCatalog.Group.timeline
    @Published private(set) var cursor:AgentReference.Key?
    @Published private(set) var rows:[AgentReference] = []
    @Published private(set) var reveal:AgentReference.Key?
    private(set) var catalog:AgentReferenceCatalog?
    @Published private(set) var hovered:AgentReference?
    private(set) var scrub:Double?
    private(set) var decodedTime:Double?

    func preview(_ ref:AgentReference,at position:Double? = nil) {
        guard query != nil else { return }
        highlight(ref.id)
        scrub = position.map { min(1,max(0,$0)) }
        if hovered?.id != ref.id {
            decodedTime = nil
            hovered = ref
        }
    }
    func endPreview(_ id:AgentReference.Key? = nil) {
        if let id, hovered?.id != id { return }
        scrub = nil
        decodedTime = nil
        if hovered != nil { hovered = nil }
    }
    func decoded(_ id:AgentReference.Key,time:Double) {
        if hovered?.id == id { decodedTime = time }
    }
    private weak var field:AssistantTextView?
    private weak var editor:EditorModel?
    private weak var session:InterviewSession?
    private var trigger:Int?
    private var dismissed:Int?
    private var editing = false
    private var generation = 0

    func connect(_ field:AssistantTextView,editor:EditorModel,session:InterviewSession) {
        self.field = field
        self.editor = editor
        self.session = session
    }
    func focusInput() {
        guard let field else { return }
        field.window?.makeFirstResponder(field)
    }
    func returnToEditor() {
        guard let field, let window = field.window, window.firstResponder === field,
              !field.hasMarkedText(), let canvas = editor?.timelineCanvas, canvas.window === window else { return }
        window.makeFirstResponder(canvas)
    }
    func open() {
        guard let field,!field.hasMarkedText() else { return }
        if query != nil { close(); return }
        _ = field.window?.makeFirstResponder(field)
        let caret = field.selectedRange().location, text = field.string as NSString
        let space = caret > 0 && caret <= text.length && Unicode.Scalar(text.character(at:caret-1)).map {
            $0.isASCII && CharacterSet.alphanumerics.contains($0)
        } == true
        field.insertText(space ? " @" : "@",replacementRange:field.selectedRange())
        updated(field,typing:true)
    }
    func close() {
        generation += 1
        dismissed = trigger
        trigger = nil
        guard query != nil else { return }
        endPreview()
        query = nil; rows = []; cursor = nil;reveal = nil;catalog = nil
    }
    func choose(_ id:AgentReferenceCatalog.Group) {
        group = id
        updateRows()
    }
    private func updateRows() {
        endPreview()
        rows = catalog?.matches(group,query ?? "") ?? []
        cursor = rows.first?.id
        reveal = cursor
    }
    func highlight(_ key:AgentReference.Key) { if cursor != key { cursor = key } }
    func accept(_ ref:AgentReference) {
        guard let field,let session,let editor,let trigger,!field.hasMarkedText(),
              let found = MentionField.Coordinator.query(in:field,agent:true),found.at == trigger,
              rows.contains(where:{ $0.id == ref.id }) else { close();return }
        do { try ref.checked(in:editor.project) }
        catch { session.problem = AgentReference.stale.message; close();return }
        let end = field.selectedRange().location
        guard end > trigger else { close(); return }
        editing = true
        close()
        session.bind(ref)
        let text = field.string as NSString
        let space = end < text.length && text.character(at:end) == 0x20 ? "" : " "
        field.insertText(ref.token+space,replacementRange:NSRange(location:trigger,length:end-trigger))
        editing = false
        refreshColor(in:field)
        field.window?.makeFirstResponder(field)
    }
    func handle(_ event:NSEvent) -> Bool {
        guard query != nil,field?.hasMarkedText() == false else { return false }
        let offset = rows.firstIndex { $0.id == cursor } ?? 0
        switch event.keyCode {
        case 53: close()
        case 36,76,48:
            if event.modifierFlags.contains(.shift) { return false }
            if rows.indices.contains(offset) { accept(rows[offset]) }
        case 125,126:
            endPreview()
            guard !rows.isEmpty else { return true }
            let i = min(rows.count-1,max(0,offset+(event.keyCode == 125 ? 1:-1)))
            cursor = rows[i].id
            reveal = cursor
        case 123,124:
            guard let sections = catalog?.sections, let index = sections.firstIndex(where:{ $0.id == group }) else { return false }
            choose(sections[min(sections.count-1,max(0,index+(event.keyCode == 124 ? 1 : -1)))].id)
        default: return false
        }
        return true
    }

    func updated(_ v:AssistantTextView,typing:Bool) {
        guard !editing, !v.hasMarkedText() else { return }
        if typing { refreshColor(in:v) }
        let found = MentionField.Coordinator.query(in:v,agent:true)
        if found == nil || found?.at != dismissed || (typing && found?.query.isEmpty == true) { dismissed = nil }
        generation += 1
        let event = generation
        // NSTextView also reports programmatic selections in updateNSView.
        // Only the last report in that run loop owns the popup.
        DispatchQueue.main.async { [weak self,weak v] in
            guard let self,let editor,let v, !v.hasMarkedText(), event == generation, v === field else { return }
            guard let found, found.at != dismissed else { close();return }
            guard trigger != found.at || found.query != query else { return }
            if catalog == nil {
                catalog = AgentReferenceCatalog(editor.project,events:editor.book.events,reserving:session?.boundReferences ?? [:])
                group = catalog?.sections.first?.items.isEmpty == true ? .all : .timeline
            }
            trigger = found.at
            query = found.query
            updateRows()
        }
    }

    private func tokens(_ text:String) -> [NSRange] {
        guard text.contains("@【"),let session,
              let regex = try? NSRegularExpression(pattern:#"@【[^】\n]+】"#) else { return [] }
        let value = text as NSString
        return regex.matches(in:text,range:NSRange(location:0,length:value.length))
            .map(\.range).filter { session.boundReferences[value.substring(with:$0)] != nil }
    }
    func refreshColor(in view:AssistantTextView) {
        guard let lm = view.layoutManager, !view.hasMarkedText() else { return }
        let all = NSRange(location:0,length:(view.string as NSString).length)
        lm.removeTemporaryAttribute(.backgroundColor,forCharacterRange:all)
        for range in tokens(view.string) {
            lm.addTemporaryAttribute(.backgroundColor,value:Theme.NS.accent.withAlphaComponent(0.18),forCharacterRange:range)
        }
    }
    func deleteToken(in view:AssistantTextView) -> Bool {
        let caret = view.selectedRange()
        guard caret.length == 0 else { return false }
        let text = view.string as NSString
        for token in tokens(view.string) {
            let end = NSMaxRange(token)
            if caret.location == end || (caret.location == end+1 && end < text.length && text.character(at:end) == 0x20) {
                view.insertText("",replacementRange:NSRange(location:token.location,length:caret.location-token.location))
                return true
            }
        }
        return false
    }
}

/// A non-modal, in-panel picker. No secondary panel or audio engine is opened.
struct AgentMentionOverlay:View {
    @ObservedObject var controller:AgentMentionController
    @ObservedObject var model:EditorModel
    @ObservedObject var session:InterviewSession
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body:some View {
        GeometryReader { proxy in
            if controller.query != nil,let catalog = controller.catalog {
                let height = proxy.size.height
                let desired = CGFloat(48 + min(5,catalog.sections.map { $0.items.count }.max() ?? 0)*50)
                let menu = min(max(198,desired),max(0,height-(height >= 240 ? 104:10)))
                let previewWidth = min(222,max(0,(height-menu-20)*16/9))
                ZStack(alignment:.bottomTrailing) {
                    Color.clear.contentShape(Rectangle()).onTapGesture { controller.close() }
                    HStack(alignment:.top,spacing:0) {
                        sidebar(catalog)
                            .frame(width:max(86,min(122,(proxy.size.width-22)*0.36)))
                            .background(Theme.ink.opacity(0.027))
                        Rectangle().fill(Theme.stroke).frame(width:1)
                        results
                    }
                    .frame(maxWidth:.infinity)
                    .frame(height:menu)
                    .background(Theme.raised)
                    .clipShape(RoundedRectangle(cornerRadius:13,style:.continuous))
                    .overlay(RoundedRectangle(cornerRadius:13,style:.continuous).strokeBorder(Theme.ink.opacity(0.15)))
                    .shadow(color:Color.black.opacity(0.27),radius:15,y:6)
                    .padding(.horizontal,10).padding(.bottom,4)
                    .transition(reduce ? .opacity : .opacity.combined(with:.offset(y:5)))
                    .accessibilityElement(children:.contain).accessibilityLabel(ui("引用素材","Mention media"))
                    .accessibilityIdentifier("agent.mentions")
                    if let item = controller.hovered {
                        // Reserve room above the menu. In a short panel
                        // overlay the sidebar, keeping result rows clickable.
                        AgentHoverPreview(item:item,media:model.media,controller:controller)
                            .id(item.id)
                            .frame(width:previewWidth > 0 ? previewWidth:88,height:previewWidth > 0 ? previewWidth*9/16 : 50)
                            .padding(.trailing,12).padding(.bottom,previewWidth > 0 ? menu+12:10)
                            .frame(maxWidth:.infinity,alignment:previewWidth > 0 ? .trailing : .leading)
                            .padding(.leading,previewWidth > 0 ? 0 : 14)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .onChange(of:model.cutStamp) { _,_ in controller.close() }
                .onChange(of:session.messageID) { _,_ in controller.close() }
            }
        }.animation(reduce ? nil : WorkspaceMotion.control(),value:controller.query != nil)
    }

    private func sidebar(_ catalog:AgentReferenceCatalog) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:3) {
                    forGroups(catalog)
                }.padding(6)
            }
            .onChange(of:controller.group) { _,id in reader.scrollTo(id) }
        }
    }
    @ViewBuilder private func forGroups(_ catalog:AgentReferenceCatalog) -> some View {
        ForEach(catalog.sections) { section in
            let selected = controller.group == section.id
            if section.id == .all {
                Rectangle().fill(Theme.stroke).frame(height:1).padding(.vertical,4).padding(.horizontal,5)
            }
            Button { controller.choose(section.id) } label: {
                HStack(spacing:5) {
                    Image(systemName:icon(section.id)).font(.system(size:11.5,weight:.medium)).frame(width:15)
                        .foregroundStyle(selected ? Theme.accent : Theme.textDim)
                    Text(section.name).lineLimit(1).truncationMode(.middle)
                        .font(.system(size: WorkspaceTokens.TypeSize.support,weight:selected ? .semibold : .regular))
                }.padding(.horizontal,6).frame(maxWidth:.infinity,minHeight:29,alignment:.leading)
                    .background(selected ? Theme.ink.opacity(0.095) : Color.clear,in:RoundedRectangle(cornerRadius:7))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).id(section.id)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .background(MagicAnchor(key:section.id == .all ? "agent.mention.pool" : "agent.mention."+section.name))
                .help(section.name)
        }
    }
    private func icon(_ group:AgentReferenceCatalog.Group) -> String {
        switch group {
        case .timeline:return "film"
        case .all:return "rectangle.stack"
        case .event:return "folder"
        case .unassigned:return "tray"
        }
    }
    private var results:some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:2) {
                    if controller.rows.isEmpty {
                        Text(controller.query?.isEmpty == true ? ui("这里还没有素材","No media here") : ui("没有匹配的素材","No matching media"))
                            .font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim)
                            .frame(maxWidth:.infinity,alignment:.center).padding(.vertical,32)
                    }
                    ForEach(Array(controller.rows.enumerated()),id:\.element.id) { index,item in
                        if controller.group == .timeline && (index == 0 || controller.rows[index-1].kind != item.kind) {
                            Text(item.kind == .audio ? ui("音频","Audio") : ui("视频","Video"))
                                .font(.system(size: WorkspaceTokens.TypeSize.micro,weight:.medium)).foregroundStyle(Theme.textDim)
                                .padding(.leading,6).padding(.top,index == 0 ? 3:9).padding(.bottom,3)
                        }
                        AgentMentionRow(item:item,media:model.media,selected:controller.cursor == item.id,
                                        index:index,controller:controller).id(item.id)
                    }
                }.padding(6)
            }.id(controller.group)
            .onChange(of:controller.reveal) { _,key in if let key { reader.scrollTo(key) } }
        }
    }
}

private struct AgentMentionRow:View {
    let item:AgentReference
    @ObservedObject var media:MediaStore
    let selected:Bool
    let index:Int
    let controller:AgentMentionController
    @State private var frame:CGImage?
    private var time:String {
        if let clip = item.clip,let track = item.track {
            return track+" · "+InterviewEvidence.clock(clip.start)
        }
        return item.kind == .image ? ui("图片","Still") : InterviewEvidence.clock(item.duration)
    }

    var body:some View {
        Button { controller.accept(item) } label: {
            HStack(spacing:9) {
                AgentMediaFrame(item:item,media:media,frame:frame,crop:true)
                    .frame(width:56,height:34)
                    .background(Theme.well).clipShape(RoundedRectangle(cornerRadius:5))
                VStack(alignment:.leading,spacing:2) {
                    Text(item.name).font(.system(size: WorkspaceTokens.TypeSize.control,weight:.medium)).lineLimit(1).truncationMode(.middle)
                    Text(time)
                        .font(.system(size: WorkspaceTokens.TypeSize.micro)).monospacedDigit().lineLimit(1).foregroundStyle(Theme.textDim)
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.padding(6)
                .background(selected ? Theme.ink.opacity(0.095) : Color.clear,in:RoundedRectangle(cornerRadius:7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .background(MagicAnchor(key:"agent.mention.row.\(index)"))
            .accessibilityLabel("\(item.name) \(time)").accessibilityAddTraits(selected ? .isSelected : [])
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    let p = point.x >= 6 && point.x <= 62 ? Double((point.x-6)/56) : nil
                    controller.preview(item,at:p)
                case .ended: controller.endPreview(item.id)
                }
            }
            .onDisappear { controller.endPreview(item.id) }
            .task(id:item.id) {
                if item.kind == .video {
                    frame = await media.mentionFrame(item,time:item.previewTime(0.08))
                }
            }
    }
}

private extension MediaStore {
    /// Use the existing bounded filmstrip cache. A missing frame is queued
    /// once. Poll the cache briefly without starting a player or opening audio.
    func mentionFrame(_ item:AgentReference,time:Double) async -> CGImage? {
        if let image = thumbnail(asset:item.assetID,time:time) { return image }
        for _ in 0..<8 {
            do { try await Task.sleep(for:.milliseconds(32)) } catch { return nil }
            if let image = cachedThumbnail(asset:item.assetID,time:time) { return image }
        }
        return nil
    }
}

private struct AgentHoverPreview:View {
    let item:AgentReference
    @ObservedObject var media:MediaStore
    let controller:AgentMentionController
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var ready = false
    @State private var frame:CGImage?
    @State private var fraction = 0.0

    var body:some View {
        GeometryReader { g in
            if ready && g.size.width > 0 {
                ZStack(alignment:.bottomLeading) {
                    AgentMediaFrame(item:item,media:media,frame:frame,crop:false)
                    if item.kind != .image {
                        Text(Timecode.simple(item.previewTime(fraction)))
                            .font(Theme.mono(10.5,.medium)).foregroundStyle(.white)
                            .padding(.horizontal,5).padding(.vertical,2)
                            .background(.black.opacity(0.72),in:RoundedRectangle(cornerRadius:4))
                            .padding(7)
                        Rectangle().fill(Theme.accent).frame(width:g.size.width*fraction,height:2)
                    }
                }
                .background(Color.black,in:RoundedRectangle(cornerRadius:9))
                .clipShape(RoundedRectangle(cornerRadius:9))
                .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(Color.white.opacity(0.22)))
                .shadow(color:.black.opacity(0.26),radius:9,y:3)
                .transition(.opacity)
            }
        }
        .animation(reduce ? nil : WorkspaceMotion.control(),value:ready)
        .task(id:reduce) {
            do { try await Task.sleep(for:.milliseconds(175)) } catch { return }
            var p = 0.08
            while !Task.isCancelled && controller.hovered?.id == item.id {
                let sample = ((controller.scrub ?? p)*80).rounded()/80
                if !ready || fraction != sample || (frame == nil && item.kind == .video) {
                    if item.kind == .video {
                        let time = item.previewTime(sample)
                        if let image = await media.mentionFrame(item,time:time), !Task.isCancelled {
                            frame = image
                            controller.decoded(item.id,time:time)
                        }
                    }
                    if Task.isCancelled { return }
                    fraction = sample
                    ready = true
                }
                if item.kind == .image { return }
                do { try await Task.sleep(for:.milliseconds(controller.scrub == nil ? 135 : 55)) } catch { return }
                if let scrub = controller.scrub { p = scrub }
                else if !reduce { p = (p + 0.025).truncatingRemainder(dividingBy:1) }
            }
        }
    }
}

private struct AgentMediaFrame:View {
    let item:AgentReference
    @ObservedObject var media:MediaStore
    let frame:CGImage?
    let crop:Bool
    var body:some View {
        GeometryReader { proxy in
            if item.kind == .audio {
                if let w = media.waveform(item.assetID, audioStreamID: item.previewAudioStreamID),!w.peaks.isEmpty {
                    Canvas { c,size in
                        var path = Path()
                        let count = max(1,Int(size.width/2))
                        let maxH = 0.4 * size.height
                        for i in 0..<count {
                            let t = item.previewTime((Double(i)+0.5)/Double(count))
                            let k = min(w.peaks.count-1,max(0,Int(t*w.peaksPerSecond)))
                            let h = max(1,min(maxH,CGFloat(w.peaks[k])*maxH))
                            path.addRect(CGRect(x:CGFloat(i)*2,y:size.height/2-h,width:1.2,height:2*h))
                        }
                        c.fill(path,with:.color(crop ? Theme.textDim : .white.opacity(0.8)))
                    }
                } else { fallback("waveform") }
            } else if let frame {
                image(Image(decorative:frame,scale:1),in:proxy.size)
            } else if let poster = media.posters[item.assetID] {
                image(Image(nsImage:poster),in:proxy.size)
            } else {
                fallback(item.kind == .image ? "photo" : "film")
            }
        }
    }
    private func image(_ value:Image,in size:CGSize) -> some View {
        value.resizable().aspectRatio(contentMode:crop ? .fill : .fit)
            .frame(width:size.width,height:size.height).clipped()
    }
    private func fallback(_ symbol:String) -> some View {
        Image(systemName:symbol).foregroundStyle(crop ? Theme.textDim : .white.opacity(0.7))
            .frame(maxWidth:.infinity,maxHeight:.infinity)
    }
}

struct AgentPlayhead:View {
    @ObservedObject var clock:Clock
    let fps:Double
    let narrow:Bool
    var body:some View {
        let timecode = Timecode.full(Double(clock.frame)/fps,fps:fps)
        HStack(spacing:4) {
            if !narrow { Image(systemName:"timeline.selection").font(.system(size:11)) }
            Text(timecode).font(Theme.mono(11,.regular)).monospacedDigit()
        }.foregroundStyle(Theme.textDim).fixedSize()
            .help(ui("发送时使用当前时间线的播放头位置","Sends the timeline playhead position with this message"))
            .accessibilityElement(children:.ignore)
            .accessibilityLabel(ui("时间线播放头 ","Timeline playhead ")+timecode)
            .accessibilityIdentifier("agent.playhead")
    }
}
