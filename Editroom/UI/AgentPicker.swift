import SwiftUI

struct AgentPicker:View {
    @ObservedObject var session:InterviewSession
    var body:some View {
        Menu {
            ForEach(EditingAgent.allCases) { agent in
                Button { session.selectAgent(agent) } label: {
                    if session.agent == agent { Label(agent.title,systemImage:"checkmark") }
                    else { Text(agent.title) }
                }
            }
        } label: {
            Text(session.agent.title)
                .font(.system(size:WorkspaceTokens.TypeSize.support,weight:.medium))
                .foregroundStyle(Theme.text).frame(minHeight:26)
        }
        .menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
        .disabled(session.busy)
        .help(ui("切换本机 Agent。之前的对话和卡片会保留。","Switch local agent. Previous messages and cards stay here."))
        .accessibilityLabel(ui("选择 Agent","Choose agent")).accessibilityValue(session.agent.title)
        .background(MagicAnchor(key:"agent.provider"))
    }
}

/// Scoped to this panel, unlike an app-wide model preference. Presentation
/// starts the handshake. Dismissal or changing timeline cancels it.
struct AgentModelPicker:View {
    @ObservedObject var session:InterviewSession
    let close:()->Void
    @State private var choices:[EditingModel]?
    @State private var problem:String?
    @State private var request = 0
    @State private var hovered:String?
    private var agent:EditingAgent { session.agent }

    var body:some View {
        GeometryReader { area in
            ZStack(alignment:.bottomLeading) {
                Color.clear.contentShape(Rectangle()).onTapGesture { close() }
                VStack(alignment:.leading,spacing:3) {
                    HStack {
                        Text(ui("选择模型","Choose model")).foregroundStyle(Theme.text)
                        Spacer()
                        Text(agent.title).foregroundStyle(Theme.textDim)
                        IconButton(symbol:"arrow.clockwise",size:22,help:ui("刷新模型","Refresh models")) { request += 1 }
                            .disabled(choices == nil && problem == nil)
                    }
                    .font(.system(size:WorkspaceTokens.TypeSize.support,weight:.medium))
                    .padding(.leading,9).padding(.trailing,4).padding(.vertical,3)
                    Rectangle().fill(Theme.stroke).frame(height:1)
                    row(nil)
                    if let choices {
                        ScrollView {
                            VStack(spacing:1) {
                                ForEach(choices) { item in row(item) }
                            }
                        }.frame(height:min(max(34,area.size.height-112),CGFloat(choices.count)*31))
                    } else if let problem {
                        Text(problem).font(.system(size:WorkspaceTokens.TypeSize.support))
                            .foregroundStyle(Theme.textDim).fixedSize(horizontal:false,vertical:true)
                            .padding(.horizontal,9).padding(.vertical,6)
                    } else {
                        HStack(spacing:8) {
                            ProgressView().controlSize(.small)
                            Text(ui("正在读取模型…","Loading models…"))
                        }.foregroundStyle(Theme.textDim).padding(9)
                    }
                }
                .font(.system(size:WorkspaceTokens.TypeSize.control))
                .padding(6).frame(width:min(260,max(120,area.size.width-26)))
                .background(Theme.panel,in:RoundedRectangle(cornerRadius:12,style:.continuous))
                .overlay(RoundedRectangle(cornerRadius:12,style:.continuous).strokeBorder(Theme.ink.opacity(0.2)))
                .shadow(color:.black.opacity(0.24),radius:15,y:6)
                .padding(.leading,13).padding(.bottom,4)
                .background(MagicAnchor(key:"agent.model.options"))
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        }
        .onExitCommand { close() }
        .task(id:request) {
            let requested = agent
            choices = nil; problem = nil
            do {
                let models = try await CodexDialog.models(agent:requested,cli:requested.requireCLI())
                guard !Task.isCancelled, requested == agent else { return }
                choices = models
            } catch {
                guard !Task.isCancelled, requested == agent else { return }
                problem = (error as? MCPToolError)?.message ?? requested.unavailable.message
            }
        }
    }

    private func row(_ item:EditingModel?) -> some View {
        let key = item?.id ?? ""
        let chosen = session.selectedModel?.id == item?.id
        return Button {
            session.selectModel(item)
            close()
        } label: {
            HStack(spacing:6) {
                Image(systemName:"checkmark").font(.system(size:11,weight:.semibold))
                    .foregroundStyle(Theme.accent).opacity(chosen ? 1 : 0).frame(width:14)
                Text(item?.title ?? ui("跟随本机默认","Use local default")).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength:0)
                if item?.recommended == true {
                    Text(ui("推荐","Suggested")).font(.system(size:11)).foregroundStyle(Theme.textDim)
                }
            }
            .padding(.horizontal,9).frame(height:30)
            .background(Theme.ink.opacity(hovered == key ? 0.1 : (chosen ? 0.055 : 0)),in:RoundedRectangle(cornerRadius:6))
            .contentShape(Rectangle())
        }
        .onHover { if $0 { hovered = key } else if hovered == key { hovered = nil } }
        .buttonStyle(.plain).accessibilityAddTraits(chosen ? [.isSelected] : [])
        .help(item?.id ?? ui("使用本机 Agent 的默认模型","Use this local agent’s default model"))
        .background(MagicAnchor(key:"agent.choice."+key))
    }
}
