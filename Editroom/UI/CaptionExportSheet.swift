import SwiftUI
import AppKit

struct CaptionExportSheet:View {
    @ObservedObject var model:EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<UUID>()
    @State private var movie = false
    @State private var working:Task<Void,Never>?
    @State private var fraction = 0.0
    @State private var error = ""
    @State private var finished:URL?
    private var visible:[CaptionTrack] { model.project.captionTracks.filter { !$0.hidden } }

    private var unresolved: Bool {
        visible.contains { selected.contains($0.id) && $0.role == .translation &&
            model.blocks(on:$0.id).contains { $0.review == "orphan" } }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:15) {
            Text(ui("导出字幕","Export captions")).font(.system(size:16,weight:.semibold))
            Text(model.timelineTitle).font(.system(size:13)).lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.textDim)
            ScrollView {
                VStack(spacing:2) {
                    ForEach(Array(model.project.captionTracks.enumerated()),id:\.element.id) { index,track in
                        let readiness = CaptionReadiness(model.blocks(on:track.id))
                        Toggle(isOn:Binding(get:{ selected.contains(track.id) },set:{ checked in
                            if checked { selected.insert(track.id) } else { selected.remove(track.id) }
                        })) {
                            HStack {
                                Text("C\(index+1)").font(Theme.mono(12)).foregroundStyle(Theme.textDim)
                                Text(track.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                if track.hidden { Text(ui("已隐藏","Hidden")).foregroundStyle(Theme.textDim) }
                                else { Text("\(model.blocks(on:track.id).count)").monospacedDigit().foregroundStyle(Theme.textDim) }
                            }.frame(height:30)
                        }.disabled(track.hidden || working != nil || finished != nil)
                        if selected.contains(track.id),!track.hidden,let note = readiness.warning {
                            Text(note).font(.system(size:12)).foregroundStyle(readiness.missing > 0 ? Theme.alert : Theme.textDim)
                                .frame(maxWidth:.infinity,alignment:.leading).padding(.leading,24)
                        }
                    }
                }
            }.frame(maxHeight:200)
            if unresolved {
                Text(ui("取消勾选失去原句的轨道，或在轨道菜单中将这些译文保留为独立文字。","Deselect the affected track, or keep the unlinked translations as text in the track menu."))
                    .fixedSize(horizontal:false,vertical:true).lineSpacing(3)
            }
            Divider()
            Text(ui("每轨一份 SRT，另附多轨 ASS 与样式清单。SRT 不含样式，ASS 的字体和逐字效果可能不同。",
                    "One SRT per track, a combined ASS and a style manifest. SRT omits styling. ASS fonts and word effects may differ."))
                .foregroundStyle(Theme.textDim).fixedSize(horizontal:false,vertical:true).lineSpacing(4)
            Toggle(ui("另存透明视频 · ProRes 4444","Include transparent video · ProRes 4444"),isOn:$movie)
                .disabled(working != nil || finished != nil)
            if working != nil {
                if movie { ProgressView(value:fraction).progressViewStyle(.linear) }
                else { ProgressView().controlSize(.small) }
            }
            if !error.isEmpty { Text(UIStrings.notice(error)).foregroundStyle(Theme.alert).textSelection(.enabled) }
            if let finished {
                Text(finished.lastPathComponent).foregroundStyle(Theme.textDim).lineLimit(1)
            }
            HStack {
                if let finished {
                    Button(ui("在访达中显示","Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([finished]) }
                    Spacer()
                    Button(ui("完成","Done")) { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button(working == nil ? ui("取消","Cancel") : ui("停止","Stop")) {
                        if let working { working.cancel() } else { dismiss() }
                    }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(ui("选择文件夹…","Choose Folder…")) { run() }
                        .keyboardShortcut(.defaultAction).disabled(selected.isEmpty || unresolved || working != nil)
                }
            }
        }
        .font(.system(size:13)).foregroundStyle(Theme.text).padding(22).frame(width:426)
        .background(Theme.panel).interactiveDismissDisabled(working != nil)
        .onAppear { selected = Set(visible.map(\.id)) }
        .onDisappear { working?.cancel() }
    }

    private func run() {
        let dialog = NSOpenPanel()
        dialog.canChooseDirectories = true;dialog.canChooseFiles = false
        dialog.canCreateDirectories = true;dialog.allowsMultipleSelection = false
        dialog.prompt = ui("导出","Export")
        guard dialog.runModal() == .OK,let parent = dialog.url else { return }
        let stem = model.timelineTitle.replacingOccurrences(of:"/",with:"-").replacingOccurrences(of:":",with:"-")
        let name = String(stem.prefix(55)).trimmingCharacters(in:CharacterSet(charactersIn:". "))
        let url = CaptionDelivery.unusedFolder(beside:parent.appendingPathComponent(name.isEmpty ? "Timeline":name))
        error = "";fraction = 0
        let ids = visible.map(\.id).filter(selected.contains)
        let includeMovie = movie
        working = Task {
            defer { working = nil }
            do {
                let snapshot = try CaptionDelivery(model.project,model:model,tracks:ids)
                try await snapshot.write(folder:url,movie:includeMovie) { value in
                    Task { @MainActor in fraction = value }
                }
                finished = url
            } catch is CancellationError { self.error = ui("已停止，未发布不完整的文件。","Stopped. No partial files published.") }
            catch { self.error = (error as? MCPToolError)?.message ?? error.localizedDescription }
        }
    }
}
