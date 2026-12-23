import SwiftUI
import WebKit
import Combine

/// Only the typeset document is web content. The toolbar, drag source and timeline are native.
struct ContentEditor: NSViewRepresentable {
    let model: EditorModel
    @ObservedObject var session: ContentSession

    func makeCoordinator() -> Coordinator { Coordinator(model) }
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "content")
        let view = WKWebView(frame: .zero, configuration: config)
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = context.coordinator
        session.webView = view
        context.coordinator.boot(view)
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.sync(view)
    }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "content")
        view.navigationDelegate = nil
        coordinator.tick = nil
        coordinator.sourceTick = nil
        if coordinator.session.webView === view { coordinator.session.caretActive = false }
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let model: EditorModel
        var session: ContentSession { model.contentSession }
        private var ready = false
        private var lastTicket = ""
        private var rendered:CutStamp?
        private var lastQuery = ""
        private var lastFont = 0
        private var lastTheme: AppTheme?
        private var usage: [(time: Double, end: Double, index: Int)] = []
        var tick: AnyCancellable?
        var sourceTick: AnyCancellable?
        init(_ model: EditorModel) {
            self.model = model
            super.init()
            tick = model.clock.$frame.throttle(for: .milliseconds(100), scheduler: RunLoop.main, latest: true)
                .sink { [weak self] _ in self?.trackTime() }
            // Follow the decoded picture, not a speculative seek or the edit's
            // playhead. Keep the expensive document out of per-frame updates.
            sourceTick = model.sourcePreview.$current
                .throttle(for:.milliseconds(40),scheduler:RunLoop.main,latest:true)
                .sink { [weak self] _ in self?.trackTime() }
        }
        func boot(_ view: WKWebView) {
            ready = false
            session.caretActive = false
            lastTicket = ""
            lastTheme = nil
            guard let url = Bundle.main.url(forResource: "ContentEditor", withExtension: "html"),
                  let html = try? String(contentsOf: url, encoding: .utf8) else {
                DispatchQueue.main.async { self.session.message = ui("无法载入本地文稿组件","Could not load the transcript editor") }
                return
            }
            view.loadHTMLString(html, baseURL: nil)
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { boot(webView) }

        func sync(_ view: WKWebView) {
            guard ready, session.webView === view, !session.document.words.isEmpty else { return }
            if lastTheme != Theme.current || lastFont != session.fontSize {
                let p = Theme.p
                let values = ["ink": p.text, "dim": p.textDim, "accent": p.accent].mapValues { String(format: "#%06X", $0) }
                view.callAsyncJavaScript("contentEditor.theme(values,lang);document.documentElement.style.fontSize=size+'px'",
                                         arguments: ["values": values, "lang":ui("zh-CN","en"), "size": session.fontSize], in: nil, in: .page, completionHandler: nil)
                lastTheme = Theme.current
                lastFont = session.fontSize
            }
            if lastTicket != session.ticket {
                let doc = session.document
                guard let data = try? JSONEncoder().encode(doc.words),
                      let string = String(data: data, encoding: .utf8) else { return }
                lastTicket = session.ticket
                rendered = model.cutStamp
                lastQuery = session.query
                session.activeIndex = -1
                usage = doc.words.enumerated().flatMap { i, w in
                    w.uses.map { (time: $0, end: $0 + (w.end - w.start), index: i) }
                }.sorted { $0.time < $1.time }
                let args: [String: Any] = [
                    "ticket": lastTicket, "scope": model.book.current.slot + "/" + doc.key, "words": string, "timeline": doc.assetID == nil,
                    "selection": session.selectionIndices as Any? ?? NSNull(),
                    "scroll": session.scroll[doc.key] ?? 0, "query": lastQuery, "reveal": session.requestReveal
                ]
                session.requestReveal = false
                view.callAsyncJavaScript("contentEditor.render({ticket,scope,words:JSON.parse(words),timeline,selection,scroll,query,reveal})",
                                         arguments: args, in: nil, in: .page) { [weak self] result in
                    if case .failure = result { self?.session.message = ui("文稿载入失败，请切换面板重试","Switch panels to reload the transcript") }
                    else { self?.trackTime() }
                }
            } else if session.query != lastQuery {
                lastQuery = session.query
                view.callAsyncJavaScript("contentEditor.search(q)", arguments: ["q": lastQuery], in: nil, in: .page, completionHandler: nil)
            }
        }

        func trackTime() {
            guard ready, session.ticket == lastTicket, let web = session.webView else { return }
            let doc = session.document
            let preview = model.sourcePreview.current
            let source = doc.assetID != nil && (doc.assetID == model.sourceReviewID ||
                (session.auditioning && preview?.asset.id == doc.assetID))
            let time = source ? (preview?.asset.id == doc.assetID ? preview?.time ?? 0 : model.browser.range.time) : model.playhead
            var lo = 0, hi = source ? doc.words.count : usage.count
            while lo < hi {
                let m = (lo + hi) / 2
                if (source ? doc.words[m].start : usage[m].time) <= time + 1e-7 { lo = m + 1 } else { hi = m }
            }
            let i:Int
            if source {
                i = lo > 0 && time < doc.words[lo-1].end ? lo-1 : -1
            } else {
                i = lo > 0 && time < usage[lo-1].end ? usage[lo-1].index : -1
            }
            guard i != session.activeIndex else { return }
            session.activeIndex = i
            web.callAsyncJavaScript("contentEditor.time(index,follow)", arguments: [
                "index": i, "follow": session.following && session.selection == nil && !session.search && !session.shelfOpen
            ], in: nil, in: .page, completionHandler: nil)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let view = message.webView, session.webView === view,
                  let data = message.body as? [String: Any], let event = data["event"] as? String else { return }
            if event == "ready" { ready = true; sync(view); return }
            guard data["ticket"] as? String == session.ticket else { return }
            let doc = session.document
            switch event {
            case "caret":
                session.caretActive = data["active"] as? Bool == true
            case "break":
                guard rendered == model.cutStamp, let name = data["kind"] as? String,
                      let kind = ContentBreak.Kind(rawValue:name),
                      let i = data["index"] as? Int, doc.words.indices.contains(i),
                      data["word"] as? String == doc.words[i].id, let offset = data["offset"] as? Int else { return }
                session.scroll[doc.key] = data["y"] as? Double
                model.changeContentBreak(kind,index:i,offset:offset)
            case "locked":
                session.message = ui("只能删除换行。修改原话请选中文字，点铅笔。","Only line breaks can be removed. Select text and click the pencil to edit speech.")
            case "select":
                guard let pair = data["pair"] as? [Int] else { return }
                if pair.isEmpty { session.choose(nil) }
                else if pair.count == 2, pair[0] >= 0, pair[1] >= pair[0], pair[1] < doc.words.count {
                    session.choose(pair[0]..<(pair[1] + 1))
                }
            case "anchor":
                guard let pair = data["pair"] as? [Int], pair.count == 2, let quote = session.selection,
                      doc.words.indices.contains(pair[0]), doc.words.indices.contains(pair[1]),
                      doc.words[pair[0]].id == quote.first, doc.words[pair[1]].id == quote.last else { return }
                if let x = data["x"] as? Double, let y = data["y"] as? Double, let bottom = data["bottom"] as? Double {
                    session.floating.anchor = CGRect(x:x,y:y,width:0,height:bottom-y)
                } else { session.floating.anchor = nil }
            case "jump":
                guard let i = data["index"] as? Int, doc.words.indices.contains(i) else { return }
                let times = doc.words[i].uses
                if let assetID = doc.assetID, (data["timeline"] as? Bool != true || times.isEmpty) {
                    model.seekSourceWord(doc.words[i],assetID:assetID)
                } else if times.count == 1 { landOnTimeline(times[0]) }
                else if !times.isEmpty {
                    let menu = NSMenu()
                    for t in times {
                        let item = menu.addItem(withTitle: ContentWorkspace.stamp(t), action: #selector(jump(_:)), keyEquivalent: "")
                        item.target = self
                        item.representedObject = t
                    }
                    menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
                }
            case "scroll": session.scroll[doc.key] = data["y"] as? Double
            case "matches":
                guard data["query"] as? String == session.query else { return }
                session.matches = data["count"] as? Int ?? 0
                session.matchIndex = data["index"] as? Int ?? 0
            case "bold", "italic": model.formatContent(event)
            case "search": session.search = true
            case "copy": session.copyQuote()
            default: break
            }
        }

        @objc func jump(_ item: NSMenuItem) {
            if let t = item.representedObject as? Double { landOnTimeline(t) }
        }
        private func landOnTimeline(_ t:Double) {
            if model.sourceReviewID != nil { model.finishSourceReview() }
            model.jumpContent(to:t)
        }
    }
}
