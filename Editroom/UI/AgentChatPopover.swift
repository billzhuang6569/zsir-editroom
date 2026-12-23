import AppKit
import SwiftUI

/// Lives with one editor tab, independently of sidebar visibility. No project writes
/// while typing. Only a request accepted by MagicAgent enters the project's history.
@MainActor
final class AgentConversation: ObservableObject {
    struct Turn: Identifiable {
        let id = UUID()
        let request: String
        let kind: MagicAgent.Kind
        var tools: [String] = []
        var result: MagicAgent.Note?
        var interruption: String?
        var editStamp: Date?
        var pending: Bool { result == nil && interruption == nil }
    }
    @Published var draft = ""
    @Published var unread = false
    @Published private(set) var turns: [Turn] = []

    func begin(_ request: String, kind: MagicAgent.Kind) {
        interrupt()
        turns.append(Turn(request: request, kind: kind))
        unread = false
        draft = ""
    }

    func record(_ tool: String) {
        guard let i = turns.indices.last, turns[i].pending else { return }
        turns[i].tools.append(tool)
    }

    func finish(_ note: MagicAgent.Note, stamp: Date) {
        guard let i = turns.indices.last, turns[i].pending else { return }
        turns[i].result = note
        turns[i].editStamp = note.changed ? stamp : nil
    }

    func interrupt(failed: Bool = false) {
        guard let i = turns.indices.last, turns[i].pending else { return }
        turns[i].interruption = failed ? ui("任务未完成","Task incomplete") : ui("已停止","Stopped")
    }

    func reset() { turns = []; draft = ""; unread = false }
}

/// One entry point. Editor commands and interview requests share one task,
/// transcript context and composer. Connections are managed in Settings.
struct AgentPanel: View {
    @ObservedObject var model:EditorModel
    @ObservedObject var chat:AgentConversation
    var body: some View {
        GeometryReader { bounds in
            InterviewPanel(model:model,session:model.interview,compact:bounds.size.height < 510,narrow:bounds.size.width < 368)
                .id(ObjectIdentifier(model.interview))
                .frame(maxWidth:.infinity,maxHeight:.infinity)
        }
        .foregroundStyle(Theme.text)
        .background(Theme.panel)
        .overlay(alignment:.leading) { Rectangle().fill(Theme.stroke).frame(width:1) }
        .onAppear { chat.unread = false }
    }
}
