import SwiftUI
import WebKit

/// One read-only web surface per open conversation. Text, theme tokens and the
/// real run phase flow in. The bridge accepts only bounded layout metrics.
struct AgentThread: NSViewRepresentable {
    let messages: [InterviewSession.Message]
    let phase: String
    @Binding var height: CGFloat
    @Binding var failed: Bool
    var deliveries: [String:CGFloat] = [:]
    var onLayout:((String,CGFloat,[String:CGFloat])->Void)?
    @Environment(\.accessibilityReduceMotion) private var reduce

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context:Context) -> Page {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let bridge = context.coordinator
        config.userContentController.add(bridge,name:"threadHeight")
        let view = Page(frame:.zero,configuration:config)
        view.setValue(false,forKey:"drawsBackground")
        view.navigationDelegate = bridge
        bridge.load(view)
        return view
    }
    func updateNSView(_ view:Page,context:Context) {
        context.coordinator.parent = self
        context.coordinator.render(view)
    }
    static func dismantleNSView(_ view:Page,coordinator:Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName:"threadHeight")
        view.navigationDelegate = nil
        view.stopLoading()
    }

    final class Page: WKWebView {
        // The whole dialogue, not an inner web page, owns scrolling.
        override func scrollWheel(with event:NSEvent) { enclosingScrollView?.scrollWheel(with:event) }
    }

    @MainActor final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var parent: AgentThread
        private var loaded = false
        private var last: Data?
        private var retries = 0
        private var layoutID = 0
        init(_ parent:AgentThread) { self.parent = parent }

        func load(_ view:WKWebView) {
            loaded = false
            last = nil
            guard let url = Bundle.main.url(forResource:"AgentConversation",withExtension:"html"),
                  let html = try? String(contentsOf:url,encoding:.utf8) else {
                DispatchQueue.main.async { self.parent.failed = true }
                return
            }
            view.loadHTMLString(html,baseURL:nil)
        }

        func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!) {
            loaded = true
            render(webView)
        }
        func webViewWebContentProcessDidTerminate(_ webView:WKWebView) {
            if retries == 0 { retries += 1; load(webView) } else { parent.failed = true }
        }
        func webView(_ webView:WKWebView,didFail navigation:WKNavigation!,withError error:Error) { parent.failed = true }
        func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) { parent.failed = true }

        private struct Contents: Encodable {
            let messages:[InterviewSession.Message]
            let step:String
            let colors:[String:String]
            let reduce:Bool
            let language:String
            let deliveries:[String:CGFloat]
        }
        func render(_ view:WKWebView) {
            guard loaded else { return }
            let p = Theme.p
            let colors = ["aui-ink":p.text,"aui-muted":p.textDim,"bubble":p.button,"accent":p.accent,"shine":p.text]
                .mapValues { String(format:"#%06X",$0) }
            let state = Contents(messages:parent.messages,step:parent.phase,colors:colors,
                                 reduce:parent.reduce,language:ui("zh-CN","en"),deliveries:parent.deliveries)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            guard let json = try? encoder.encode(state), json != last, let string = String(data:json,encoding:.utf8) else { return }
            last = json
            layoutID += 1
            view.callAsyncJavaScript("window.renderConversation({...JSON.parse(payload),layoutID})",
                                     arguments:["payload":string,"layoutID":String(layoutID)],in:nil,in:.page) { [weak self] result in
                if case .failure = result { self?.parent.failed = true }
            }
        }
        func userContentController(_ controller:WKUserContentController,didReceive message:WKScriptMessage) {
            guard message.frameInfo.isMainFrame, message.name == "threadHeight",
                  let size = message.body as? [String:Any],
                  size["layoutID"] as? String == String(layoutID),
                  let slots = size["slots"] as? [String:NSNumber],
                  Set(slots.keys) == Set(parent.deliveries.keys),
                  let id = size["message"] as? String, id == parent.messages.last?.id.uuidString,
                  let h = size["height"] as? NSNumber, let y = size["top"] as? NSNumber else { return }
            let height = CGFloat(h.doubleValue), top = CGFloat(y.doubleValue)
            guard height.isFinite, height >= 2, height <= 131072, top.isFinite, top >= 0, top <= height else { return }
            let positions = slots.mapValues { CGFloat($0.doubleValue) }
            guard positions.allSatisfy({ $1.isFinite && $1 >= 0 && $1 + (parent.deliveries[$0] ?? 0) <= height+1 }) else { return }
            if parent.height != height { parent.height = height }
            parent.onLayout?(id,top,positions)
        }
    }
}
