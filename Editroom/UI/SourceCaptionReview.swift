import SwiftUI

/// Accessible entry for keyboard users and suggestions in silent gaps that have no block to hit.
struct CaptionReviewAccess:View {
    @ObservedObject var model:EditorModel
    let source:UUID?
    @State private var open = false
    @State private var index = 0

    var body:some View {
        let items = model.captionReviews(source:source)
        if !items.isEmpty {
            let label = ui("核对 \(items.count) 处字幕","Review \(items.count) changes")
            Button { index = 0; open = true } label:{
                HStack(spacing:WorkspaceTokens.Space.tight) {
                    Image(systemName:"arrow.triangle.2.circlepath")
                    Text("\(items.count)").monospacedDigit()
                }.font(.system(size:WorkspaceTokens.TypeSize.micro,weight:.medium))
                    .foregroundStyle(Theme.review).padding(.horizontal,WorkspaceTokens.Space.pair)
                    .frame(minWidth:24,minHeight:28).contentShape(Rectangle())
            }.buttonStyle(.plain).help(label).accessibilityLabel(label)
            .popover(isPresented:$open) {
                if !items.isEmpty {
                let i = min(index,items.count-1)
                let item = items[i]
                VStack(spacing:4) {
                    if items.count > 1 {
                        HStack {
                            Button { index = i-1 } label:{ Image(systemName:"chevron.left") }.disabled(i == 0)
                                .accessibilityLabel(ui("上一处","Previous"))
                            Text("\(i+1) / \(items.count)").monospacedDigit()
                            Button { index = i+1 } label:{ Image(systemName:"chevron.right") }.disabled(i+1 == items.count)
                                .accessibilityLabel(ui("下一处","Next"))
                        }.padding(.top,8)
                    }
                    SourceCaptionHover(change:item,width:SourceCaptionHover.preferredWidth,available:model.availableReviews(item),close:{ open = false }) { accept,all in
                        open = false
                        model.finishReview(item,accept:accept,all:all)
                    }
                }.background(Color(hex:Theme.p.sheet))
                }
            }
        }
    }
}

@MainActor extension EditorModel {
    func availableReviews(_ item:CaptionChangeReview) -> Int {
        captionReviews(source:item.source).filter { $0.batch == item.batch && !$0.locked && !$0.conflict }.count
    }
}

/// Shared by the inspector popover and the timeline hover. Diff graphemes so
/// CJK, combining characters and emoji are never split into individual scalars.
struct CaptionInlineDiff {
    enum Kind { case same, removed, added }
    struct Run:Equatable {
        var kind:Kind
        var text:String
        var visible:String {
            let line = text.replacingOccurrences(of:"\n",with:"↵")
            guard kind != .same else { return line }
            return line.replacingOccurrences(of:" ",with:"·").replacingOccurrences(of:"\t",with:"⇥")
        }
    }
    var runs:[Run] = []

    init(_ before:String,_ after:String) {
        let a = Array(before), b = Array(after)
        var prefix = 0, suffix = 0
        while prefix < min(a.count,b.count), a[prefix] == b[prefix] { prefix += 1 }
        while suffix < min(a.count,b.count)-prefix, a[a.count-1-suffix] == b[b.count-1-suffix] { suffix += 1 }
        func append(_ kind:Kind,_ chars:ArraySlice<Character>) {
            if !chars.isEmpty { runs.append(Run(kind:kind,text:String(chars))) }
        }
        append(.same,a[..<prefix])
        let old = Array(a[prefix..<(a.count-suffix)]), new = Array(b[prefix..<(b.count-suffix)])
        if old.count + new.count > 1600 || old.isEmpty || new.isEmpty {
            // Bound work for pasted scripts, keeping the common ends only once.
            append(.removed,old[...])
            append(.added,new[...])
        } else {
            let delta = new.difference(from:old)
            let minus = Set(delta.removals.compactMap { if case .remove(let i,_,_) = $0 { return i }; return nil })
            let plus = Set(delta.insertions.compactMap { if case .insert(let i,_,_) = $0 { return i }; return nil })
            var i = 0, j = 0
            while i < old.count || j < new.count {
                let start = i, added = j
                while minus.contains(i) { i += 1 }
                while plus.contains(j) { j += 1 }
                append(.removed,old[start..<i])
                append(.added,new[added..<j])
                let common = i
                while i < old.count && j < new.count && !minus.contains(i) && !plus.contains(j) { i += 1; j += 1 }
                append(.same,old[common..<i])
            }
        }
        append(.same,a.suffix(suffix))
    }

    var text:Text {
        runs.reduce(Text("")) { output,run in
            let fragment = Text(verbatim:run.visible)
            switch run.kind {
            case .same: return output + fragment.foregroundColor(Theme.text)
            case .removed: return output + fragment.strikethrough().foregroundColor(Theme.textDim)
            case .added: return output + fragment.fontWeight(.semibold).foregroundColor(Theme.review)
            }
        }
    }
}

private struct ReviewButton:ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    func makeBody(configuration:Configuration) -> some View {
        configuration.label
            .font(.system(size:WorkspaceTokens.TypeSize.micro,weight:primary ? .semibold : .regular))
            .foregroundStyle(enabled ? (primary ? Theme.text : Theme.textDim) : Theme.textFaint)
            .padding(.horizontal,WorkspaceTokens.Space.item)
            .frame(minWidth:WorkspaceTokens.Space.group,minHeight:WorkspaceTokens.Space.group)
            .background(configuration.isPressed ? Theme.control : hovered && enabled ? Theme.buttonHover : primary && enabled ? Theme.button : .clear,
                        in:RoundedRectangle(cornerRadius:WorkspaceTokens.Radius.control,style:.continuous))
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .animation(WorkspaceMotion.control(hovered),value:hovered)
    }
}

struct SourceCaptionHover:View {
    let change:CaptionChangeReview
    let width:CGFloat
    let available:Int
    let close:()->Void
    let action:(Bool,Bool)->Void

    static let preferredWidth:CGFloat = 236

    var body:some View {
        let shape = RoundedRectangle(cornerRadius:WorkspaceTokens.Radius.popover,style:.continuous)
        VStack(alignment:.leading,spacing:WorkspaceTokens.Space.pair) {
            if change.locked || change.conflict {
                Label(change.locked ? ui("字幕已锁定","Caption locked") : ui("此处已另行修改","Edited here"),
                      systemImage:change.locked ? "lock" : "pencil")
                    .font(.system(size:WorkspaceTokens.TypeSize.micro)).foregroundStyle(Theme.textDim)
            }
            ScrollView(.vertical) {
                CaptionInlineDiff(change.before,change.after).text
                    .font(.system(size:WorkspaceTokens.TypeSize.support)).lineSpacing(2)
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .accessibilityLabel(change.tip)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight:WorkspaceTokens.TypeSize.supportLine*4).fixedSize(horizontal:false,vertical:true)
            .padding(.horizontal,WorkspaceTokens.Space.tight)
            HStack(spacing:WorkspaceTokens.Space.tight) {
                Button(ui("忽略","Ignore")) { action(false,false) }
                Spacer(minLength:0)
                Button(ui("全部更新","Update all")) { action(true,true) }
                    .disabled(available == 0)
                    .help(batchHelp).accessibilityLabel(batchHelp)
                    .accessibilityIdentifier("captions.updateAll")
                    .background(MagicAnchor(key:"captions.updateAll"))
                Button(ui("更新","Update")) { action(true,false) }
                    .buttonStyle(ReviewButton(primary:true))
                    .disabled(change.locked)
                    .accessibilityIdentifier("captions.updateOne")
                    .background(MagicAnchor(key:"captions.updateOne"))
            }.buttonStyle(ReviewButton())
        }
        .foregroundStyle(Theme.text)
        .padding(WorkspaceTokens.Space.item)
        .padding(.top,WorkspaceTokens.Space.tight)
        .frame(width:width,alignment:.leading)
        .background(Color(hex:Theme.p.sheet),in:shape)
        .overlay(shape.strokeBorder(Theme.ink.opacity(0.15),lineWidth:1).allowsHitTesting(false))
        .shadow(color:.black.opacity(0.14),radius:4,y:2)
        .onExitCommand(perform:close)
    }

    private var batchHelp:String {
        switch change {
        case .original: return ui("更新本时间线中该素材的 \(available) 处字幕","Update \(available) uses of this source on this timeline")
        case .job: return ui("更新本次识别中的 \(available) 处字幕","Update \(available) changes from this recognition job")
        }
    }
}
