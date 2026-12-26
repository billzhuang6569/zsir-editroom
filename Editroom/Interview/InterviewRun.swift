import Foundation
import Network
import CryptoKit

enum CutHash {
    static func bytes(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func text(_ s: String) -> String { bytes(Data(s.utf8)) }
    static func json(_ value: Any) throws -> String {
        // On macOS the writer raises an Objective-C exception for non-JSON values.
        guard JSONSerialization.isValidJSONObject(value) else {
            throw MCPToolError(ui("无法读取剪辑工具返回的数据。","Invalid response from an editing tool."))
        }
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }
}

struct InterviewSkill {
    static let files = ["SKILL.md", "interview.md", "studio.md", "selection-v1.schema.json"]
    static let pin = "8f2062753403845d4c89bdc01861c7e526828d021ac866ca81269231ba8a111e"
    let version = "46B.11"
    let instructions: String
    let contents: [String:String]
    let digest: String

    static func load(root: URL? = nil) throws -> Self {
        let dir = root ?? Bundle.main.resourceURL?.appendingPathComponent("tancut-edit-master")
        var data = Data(), parts = [String]()
        for name in files {
            let url = dir?.appendingPathComponent(name)
            let flat = root == nil ? Bundle.main.resourceURL?.appendingPathComponent(name) : nil
            guard let raw = url.flatMap({ try? Data(contentsOf: $0) }) ?? flat.flatMap({ try? Data(contentsOf: $0) }),
                  let text = String(data: raw, encoding: .utf8) else {
                throw MCPToolError(ui("剪辑规则缺失，请重新安装完整的 46B。","Editing instructions are missing. Reinstall the complete 46B build."))
            }
            data.append(raw)
            parts.append(text)
        }
        let hash = CutHash.bytes(data)
        guard hash == pin else { throw MCPToolError(ui("剪辑规则与当前版本不匹配，未生成草稿。","This build has incompatible editing instructions. No draft was created.")) }
        return Self(instructions: parts.dropLast().joined(separator: "\n"), contents:Dictionary(uniqueKeysWithValues:zip(files,parts)), digest: hash)
    }
}

/// One ephemeral, loopback-only MCP server per interview turn. It has no reference to
/// the editor's global MCP route. The caller gives it only a snapshot and draft operations.
@MainActor
final class InterviewRun {
    typealias Tool = @MainActor (String, [String: Any]) throws -> [String: Any]
    struct Result {
        let text: String
        let calls: [String]
        let elapsed: TimeInterval
        let model: String?
        let firstResult: TimeInterval?
    }
    private var listener: NWListener?
    private var process: Process?
    private var started = Date(), activity = Date()
    private var firstResult: TimeInterval?
    private var cancelled = false, timedOut = false, closed = false
    private var calls: [String] = []
    private var successful = Set<String>()
    private let bearer = UUID().uuidString + UUID().uuidString
    private var tool: Tool?
    private var definitions: [[String: Any]] = []
    private var instructions = ""
    var onCall: ((String) -> Void)?
    // Only the isolated selftest entry point sets these. No user defaults or global
    // config are read to override a real task's time budget or rules.
    var testDeadline: Double?
    var testConfig: String?
    var testToolCalls = [(String,[String:Any])]()

    static func accepts(code: Int32, failed: Bool, cancelled: Bool, completed: Bool, evidence: Bool) -> Bool {
        code == 0 && !failed && !cancelled && completed && evidence
    }

    func stop() {
        cancelled = true
        close()
        guard let p = process, p.isRunning else { return }
        let pid = p.processIdentifier
        let group = pid > 1 && getpgid(pid) == pid
        if group { kill(-pid, SIGTERM) } else { p.terminate() }
        Task {
            try? await Task.sleep(for: .seconds(2))
            if p.isRunning && p.processIdentifier == pid && pid > 1 {
                kill(group && getpgid(pid) == pid ? -pid : pid, SIGKILL)
            }
        }
    }

    private func close() {
        closed = true
        listener?.cancel()
        listener = nil
        tool = nil
    }

    private func listen() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        let server = try NWListener(using: params, on: .any)
        listener = server
        let key = "Bearer " + bearer
        server.newConnectionHandler = { [weak self] conn in
            MCPServer.accept(conn) { [weak self] conn, req in
                guard req.path == "/mcp", req.headers["origin"] == nil,
                      req.headers["host"]?.hasPrefix("127.0.0.1:") == true,
                      req.headers["authorization"] == key else { return MCPServer.send(conn, "403 Forbidden") }
                guard req.method == "POST" else { return MCPServer.send(conn, "405 Method Not Allowed") }
                guard let request = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] else {
                    return MCPServer.send(conn, "400 Bad Request")
                }
                guard request["id"] != nil else { return MCPServer.send(conn, "202 Accepted") }
                Task { @MainActor in
                    guard let self, !self.closed else { return MCPServer.send(conn, "410 Gone") }
                    MCPServer.sendJSON(conn, self.reply(request), session: nil)
                }
            }
        }
        server.start(queue: MCPServer.queue)
        for _ in 0..<200 {
            if case .ready = server.state, let port = server.port { return port.rawValue }
            if case .failed = server.state { break }
            if cancelled { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw MCPToolError(ui("本机剪辑工具未能启动，请重试。","The local editing tool could not start. Try again."))
    }

    private func reply(_ req: [String: Any]) -> [String: Any] {
        if let hello = MCPHandler.reply(to: req, instructions: instructions, tools: definitions) { return hello }
        let id = req["id"] ?? NSNull()
        guard req["method"] as? String == "tools/call",
              let params = req["params"] as? [String: Any], let name = params["name"] as? String,
              definitions.contains(where: { $0["name"] as? String == name }), let tool, !cancelled
        else { return MCPServer.error(id, -32601, "Tool unavailable in this interview") }
        let args = params["arguments"] as? [String: Any] ?? [:]
        activity = Date()
        calls.append(name)
        onCall?(name)
        let result: [String: Any]
        do {
            guard calls.count <= 45 else { throw MCPToolError(ui("本轮调用过多，请缩小范围。","Too many actions in this request. Select a shorter range.")) }
            let response = try tool(name, args)
            let text = try CutHash.json(response)
            successful.insert(name)
            if firstResult == nil && ["search_segments","search_content","select_content"].contains(name),
               let hits = (response["items"] ?? response["selected"]) as? [Any], !hits.isEmpty {
                firstResult = Date().timeIntervalSince(started)
            }
            result = ["content": [["type":"text","text":text]], "isError":false]
        } catch {
            result = MCPTools.failure((error as? MCPToolError)?.message ?? "无法处理此选段，请重新读取候选。")
        }
        return ["jsonrpc":"2.0", "id":id, "result":result]
    }

    func start(cli: URL, skill: InterviewSkill, prompt: String, reference: String,
               tools: [[String: Any]], model: String = "", tool: @escaping Tool) async throws -> Result {
        guard !closed && self.tool == nil else { throw CancellationError() }
        self.tool = tool
        definitions = tools
        instructions = skill.instructions + "\n" + reference
        defer { close(); process = nil }
        let port = try await listen()
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("tancut-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        if CommandLine.arguments.contains("--selftest") {
            if let config = testConfig {
                let dir = folder.appendingPathComponent(".codex",isDirectory:true)
                try fm.createDirectory(at:dir,withIntermediateDirectories:false)
                try config.write(to:dir.appendingPathComponent("config.toml"),atomically:true,encoding:.utf8)
            }
            for (i,entry) in testToolCalls.enumerated() {
                _ = reply(["jsonrpc":"2.0","method":"tools/call","id":i,"params":["name":entry.0,"arguments":entry.1]])
            }
        }
        let input = Pipe(), stdout = Pipe(), stderr = Pipe(), p = Process()
        p.executableURL = cli
        p.currentDirectoryURL = folder
        p.standardInput = input
        p.standardOutput = stdout
        p.standardError = stderr
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = cli.deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["TANCUT_INTERVIEW_TOKEN"] = bearer
        p.environment = env
        var args = ["exec","--ignore-user-config","--ephemeral","--json","--skip-git-repo-check",
                    "--sandbox","read-only","-C",folder.path, "-c", "approval_policy=\"never\"",
                    "-c","features.shell_tool=false", "-c","model_reasoning_effort=\"low\"",
                    "-c","mcp_servers.tancut.url=\"http://127.0.0.1:\(port)/mcp\"",
                    "-c","mcp_servers.tancut.bearer_token_env_var=\"TANCUT_INTERVIEW_TOKEN\"",
                    "-c","mcp_servers.tancut.required=true","-c","mcp_servers.tancut.startup_timeout_sec=15"]
        if !model.isEmpty { args += ["-m", model] }
        p.arguments = args + ["-"]
        let brief = Data((instructions + "\n本轮用户请求（原话）：\n" + prompt).utf8)
        guard !cancelled && !Task.isCancelled else { throw CancellationError() }
        do { try p.run() } catch { throw MCPToolError(ui("无法启动 Codex CLI，请检查安装。","Codex CLI could not start. Check the installation.")) }
        process = p
        started = Date()
        activity = started
        let seen = MCPLocked<Date?>(nil)
        let hardLimit = CommandLine.arguments.contains("--selftest") ? testDeadline ?? 420 : 420
        let watch = Task { [weak self] in
            while let self, !Task.isCancelled, p.isRunning {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { break }
                let tick = seen.value
                let idle = Date().timeIntervalSince(max(tick ?? self.started, self.activity))
                if idle > (tick == nil && self.calls.isEmpty ? 30 : 120) || Date().timeIntervalSince(self.started) > hardLimit {
                    self.timedOut = true
                    self.stop()
                    break
                }
            }
        }
        defer { watch.cancel() }
        let send = Task.detached {
            try? input.fileHandleForWriting.write(contentsOf: brief)
            try? input.fileHandleForWriting.close()
        }
        let diagnostics = Task.detached { () -> String in
            var tail = Data()
            while true {
                let chunk = stderr.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                tail.append(chunk)
                if tail.count > 65536 { tail = tail.suffix(65536) }
            }
            return String(decoding: tail, as: UTF8.self)
        }
        let stream = await Task.detached { () -> InterviewEvents in
            var parser = InterviewEvents()
            while true {
                let chunk = stdout.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                seen.value = Date()
                parser.feed(chunk)
            }
            parser.finish()
            p.waitUntilExit()
            return parser
        }.value
        let errors = await diagnostics.value
        _ = await send.value
        if timedOut { throw MCPToolError(ui("Codex 长时间没有响应。已停止本轮，原剪辑未变。","Codex timed out. The original edit is unchanged.")) }
        guard !cancelled, !Task.isCancelled else { throw CancellationError() }
        guard Self.accepts(code: p.terminationStatus, failed: stream.failed, cancelled: cancelled,
                           completed: stream.completed, evidence: successful.contains("get_context")) else {
            let diagnostic = (errors + stream.error).lowercased()
            if diagnostic.contains("sign in") || diagnostic.contains("login") || diagnostic.contains("401") {
                throw MCPToolError(ui("Codex 登录已失效，请在终端运行 codex login 后重试。","Sign in again with codex login in Terminal, then retry."))
            }
            if diagnostic.contains("usage limit") || diagnostic.contains("rate limit") {
                throw MCPToolError(ui("Codex 本次额度不足，请稍后再试。","Codex has reached its usage limit. Try again later."))
            }
            if diagnostic.contains("mcp startup failed") || diagnostic.contains("failed to initialize") {
                throw MCPToolError(ui("Codex 未连接到本轮工具。请检查 CLI 版本后重试。","Codex could not connect to the editing tools. Check the CLI version and retry."))
            }
            if diagnostic.contains("model") && ["not supported","access","permission","not found","forbidden"].contains(where:diagnostic.contains) {
                throw MCPToolError(ui("当前 Codex 账号无可用模型，请检查账号和模型权限后重试。","No model is available for this Codex account. Check model access and retry."))
            }
            throw MCPToolError(ui("Codex 未返回有效的剪辑证据（退出码 \(p.terminationStatus)，调用 \(calls.count) 次）。原剪辑未变。","Codex did not return a verifiable edit (exit \(p.terminationStatus), \(calls.count) calls). The original is unchanged."))
        }
        return Result(text: stream.text, calls: calls, elapsed: Date().timeIntervalSince(started),
                      model: stream.model ?? (model.isEmpty ? nil : model), firstResult: firstResult)
    }
}

struct InterviewEvents {
    private var buffer = Data()
    private(set) var text = "", error = ""
    private(set) var failed = false, completed = false
    private(set) var model: String?
    mutating func feed(_ piece: Data) {
        buffer.append(piece)
        while let end = buffer.firstIndex(of: 10) {
            let line = buffer.prefix(upTo: end)
            buffer.removeSubrange(...end)
            if !line.isEmpty { parse(line) }
        }
        if buffer.count > 8 << 20 { failed = true; buffer.removeAll() }
    }
    mutating func finish() {
        if !buffer.isEmpty { let tail = buffer; buffer.removeAll(); parse(tail) }
    }
    private mutating func parse(_ data: Data) {
        guard data.count <= 8 << 20, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { failed = true; return }
        if let name = obj["model"] as? String { model = name }
        switch type {
        case "item.completed":
            if let item = obj["item"] as? [String: Any], item["type"] as? String == "agent_message" {
                text = String((item["text"] as? String ?? "").prefix(4000))
            }
        case "turn.completed": completed = true
        case "turn.failed","error":
            failed = true
            error = String(String(decoding: data, as: UTF8.self).prefix(3000))
        default: break
        }
    }
}
