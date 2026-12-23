import Foundation

/// A registration is created only when the user connects a supported application.
/// The shell launcher contains a path, never the value. The HTTP session and display
/// name cannot confer a grant. All checks use the registration the client presented.
struct AgentRegistration {
    static let clients = ["codex","claude-app","claude-code","antigravity"]
    let home: URL

    var folder: URL { home.appendingPathComponent("Library/Application Support/zsir-editroom/Agents/Connections",isDirectory:true) }
    func file(_ source: String) -> URL { folder.appendingPathComponent(source + ".connection") }
    private func read(_ source: String) -> String? {
        guard Self.clients.contains(source),
              let value = try? String(contentsOf:file(source),encoding:.utf8), value.count == 72 else { return nil }
        return value
    }
    func exists(_ source: String) -> Bool { read(source) != nil }
    func issue(_ source: String) throws {
        guard Self.clients.contains(source) else { throw MCPToolError("未知的外部剪辑客户端。") }
        let fm = FileManager.default
        try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:folder.path)
        if exists(source) { return }
        let value = UUID().uuidString + UUID().uuidString
        try Data(value.utf8).write(to:file(source),options:.atomic)
        try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:file(source).path)
    }
    func revoke(_ source: String) throws {
        guard Self.clients.contains(source) else { return }
        let file = file(source)
        if FileManager.default.fileExists(atPath:file.path) { try FileManager.default.removeItem(at:file) }
    }
    func identify(source: String?, header: String?) -> String? {
        guard let source, let header, let issued = read(source), header == "Bearer " + issued else { return nil }
        return source + "." + CutHash.text(issued).prefix(20)
    }
}

extension AgentApp {
    var connectionName: String {
        switch self {
        case .chatgpt: return "codex"
        case .claude: return "claude-app"
        case .claudeCode: return "claude-code"
        case .antigravity: return "antigravity"
        }
    }
}

enum InterviewResources {
    static func available(_ tools: [[String:Any]]) -> Bool {
        tools.contains { $0["name"] as? String == "apply_cut_draft" }
    }
    static func capabilities(_ tools: [[String:Any]]) -> [String:Any] {
        var out: [String:Any] = ["tools":["listChanged":false]]
        if available(tools) {
            out["prompts"] = ["listChanged":false]
            out["resources"] = ["listChanged":false,"subscribe":false]
        }
        return out
    }
    static func answer(_ method: String, params: [String:Any], tools: [[String:Any]]) -> [String:Any]? {
        let enabled = available(tools)
        let name = "zsir-edit-master", prefix = "editroom://skills/" + name + "/"
        let items = enabled ? InterviewSkill.files.map { ["uri":prefix+$0,"name":$0,"mimeType":$0.hasSuffix(".json") ? "application/json" : "text/markdown"] } : []
        switch method {
        case "resources/list": return ["resources":items]
        case "resources/templates/list": return ["resourceTemplates":[Any]()]
        case "prompts/list": return ["prompts":enabled ? [["name":name,"description":"使用原话和词界组接采访，遵循当前目标时间线和版本。"]] : []]
        case "resources/read":
            guard let item = items.first(where:{ $0["uri"] == params["uri"] as? String }),
                  let file = item["name"], let bundle = try? InterviewSkill.load(),
                  let text = bundle.contents[file] else { return nil }
            return ["contents":[["uri":prefix+file,"mimeType":item["mimeType"] ?? "text/plain","text":text]]]
        case "prompts/get":
            guard enabled, params["name"] as? String == name, let bundle = try? InterviewSkill.load() else { return nil }
            let text = bundle.instructions + "\n以上为选材规则。外部已连接客户端可直接编辑。按用户要求使用明确目标、当前草稿的版本和摘要，重试时使用相同 operationID。"
            return ["messages":[["role":"user","content":["type":"text","text":text]]]]
        default: return nil
        }
    }
}
