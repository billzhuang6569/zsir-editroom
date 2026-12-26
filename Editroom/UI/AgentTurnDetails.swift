import SwiftUI

struct AgentTurnDetails:View {
    let trace:AgentTurnTrace
    @State private var open = false
    private func seconds(_ time:Double) -> String { String(format:"%.1f s", time) }
    var body:some View {
        DisclosureGroup(isExpanded:$open) {
            if open {
                VStack(alignment:.leading,spacing:6) {
                    if let model = trace.model { Text(model) }
                    if let ready = trace.ready { Text(ui("发送后等待连接 ","Connection wait ")+seconds(ready)) }
                    if trace.retries > 0 { Text(ui("重试次数 ","Retries ")+String(trace.retries)) }
                    if let time = trace.firstTool { Text(ui("首次调用工具 ","First tool ")+seconds(time)) }
                    ForEach(trace.calls.indices,id:\.self) { i in
                        let call = trace.calls[i]
                        Text(call.name).fontWeight(.medium).monospaced()
                        if !call.detail.isEmpty { Text(call.detail).foregroundStyle(Theme.text) }
                    }
                    if trace.truncated { Text(ui("仅显示部分记录","Partial record")) }
                    if !trace.answer.isEmpty { Text(ui("模型回复","Model response")).fontWeight(.medium); Text(trace.answer) }
                }.textSelection(.enabled).fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
            }
        } label: {
            Text(ui("本轮记录","Turn details")+" · "+seconds(trace.elapsed)).monospacedDigit()
        }.font(.system(size:WorkspaceTokens.TypeSize.support)).foregroundStyle(Theme.textDim)
    }
}
