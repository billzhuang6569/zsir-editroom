import SwiftUI

struct SourceCaptionReviewBar:View {
    @ObservedObject var model:EditorModel
    var body:some View {
        let differences = model.sourceDifferences
        if !differences.isEmpty {
            let allowed = differences.filter { !$0.locked }
            let locked = differences.count-allowed.count
            HStack(spacing:6) {
                Button {
                    let next = differences.first(where:{ $0.rows[0].start > model.playhead+0.001 }) ?? differences[0]
                    model.selectCaptions(Set(next.rows.map(\.id)))
                    model.jumpContent(to:next.rows[0].start)
                    model.captionLocate.send()
                } label:{
                    HStack(spacing:5) {
                        Image(systemName:"arrow.triangle.2.circlepath").foregroundStyle(Theme.review)
                        Text(ui("素材有 \(differences.count) 处更新","\(differences.count) source changes")).lineLimit(1)
                    }.frame(minHeight:28)
                }.buttonStyle(.plain).help(ui("定位下一处变化","Go to next change"))
                Spacer(minLength:0)
                Button(allowed.isEmpty ? ui("已锁定","Locked") : locked == 0 ? ui("全部更新","Update all") : ui("更新 \(allowed.count) 处","Update \(allowed.count)")) {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    model.applySourceUpdates()
                }.controlSize(.small).disabled(allowed.isEmpty || model.cutInFlight || model.captionRecognitionActive)
                    .accessibilityIdentifier("captions.updateAll")
                    .background(MagicAnchor(key:"captions.updateAll"))
                    .help(ui("仅更新这条时间线，跳过已锁定的字幕。可一次撤销。","Update unlocked captions on this timeline in one undo step."))
            }.padding(.horizontal,8).padding(.vertical,3)
                .font(.system(size: WorkspaceTokens.TypeSize.support,weight:.medium)).foregroundStyle(Theme.text)
                .background(Theme.raised,in:RoundedRectangle(cornerRadius:8))
        }
    }
}

struct SourceCaptionHover:View {
    let change:SourceCaptionDifference
    let width:CGFloat
    let update:()->Void

    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Text(ui("素材字幕已更新","Source caption changed"))
                    .font(.system(size: WorkspaceTokens.TypeSize.control,weight:.semibold)).lineLimit(1)
                Spacer(minLength:2)
                IconButton(symbol:change.locked ? "lock" : "arrow.triangle.2.circlepath",size:28,
                           help:change.locked ? ui("请先解锁","Unlock first") : ui("更新此处","Update this occurrence"),action:update)
                    .disabled(change.locked)
                    .accessibilityIdentifier("captions.updateOne")
                    .background(MagicAnchor(key:"captions.updateOne"))
            }
            comparison(ui("时间线","Edit"),change.before,dim:true)
            comparison(ui("素材","Source"),change.after.isEmpty ? ui("隐藏字幕","Hidden") : change.after,dim:false)
        }.foregroundStyle(Theme.text).padding(.horizontal,12).padding(.top,6).padding(.bottom,12)
            .frame(width:width,alignment:.leading)
            .background(Theme.raised,in:RoundedRectangle(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(Theme.ink.opacity(0.2)).allowsHitTesting(false))
            .shadow(color:.black.opacity(0.2),radius:6,y:2)
    }

    private func comparison(_ title:String,_ text:String,dim:Bool) -> some View {
        HStack(alignment:.firstTextBaseline,spacing:8) {
            Text(title).frame(width:43,alignment:.leading).font(.system(size: WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim)
            Text(text).font(.system(size: WorkspaceTokens.TypeSize.control)).foregroundStyle(dim ? Theme.textDim : Theme.text)
                .lineLimit(3).fixedSize(horizontal:false,vertical:true)
        }
    }
}
