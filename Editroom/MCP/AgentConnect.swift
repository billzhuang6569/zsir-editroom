import AppKit
import Foundation

/// The AI apps Tan Cut：探咔 can connect to with one click.
enum AgentApp: String, CaseIterable, Identifiable {
    case claude, chatgpt, claudeCode, antigravity
    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: "Claude"
        case .chatgpt: "ChatGPT"
        case .claudeCode: "Claude Code"
        case .antigravity: "Antigravity"
        }
    }

    /// The name the app's cursor uses in the timeline.
    var cursorName: String {
        switch self {
        case .claude, .claudeCode: "Claude"
        case .chatgpt: "Codex"
        case .antigravity: "Antigravity"
        }
    }

    var download: URL? {
        switch self {
        case .claude: URL(string: "https://claude.ai/download")
        case .chatgpt: URL(string: "https://chatgpt.com/download")
        case .claudeCode: nil
        case .antigravity: URL(string: "https://antigravity.google/download")
        }
    }
}

/// Adds Tan Cut：探咔 to the Claude app, ChatGPT's Codex and Claude Code, and takes it out again.
///
/// - Claude: Tan Cut：探咔 makes a Claude extension (an .mcpb file) and opens it in Claude, which asks the
///   person to install it.
/// - ChatGPT: adds an `[mcp_servers.tancut]` section to Codex's settings (~/.codex/config.toml),
///   used by Codex in the ChatGPT app.
/// - Claude Code: runs `claude mcp add` for this user.
/// - Antigravity: adds `tancut` to its MCP servers (~/.gemini/config/mcp_config.json).
///
/// Every route starts Tan Cut：探咔's own connection program, `Tan Cut：探咔 --mcp` (see MCPBridge).
@MainActor
final class AgentConnect: ObservableObject {
    static let shared = AgentConnect()

    enum State: Equatable {
        case missing        // the app isn't on this Mac
        case ready          // can connect
        case waiting        // Claude's install box is open
        case connected
        case working
        case failed(String)
    }

    @Published private(set) var states: [AgentApp: State] = [:]

    /// Where settings live. Self-tests point this at a throwaway folder.
    var home = FileManager.default.homeDirectoryForCurrentUser
    /// Self-tests make the Claude extension without opening it.
    var openInClaude = true

    static let claudeBundleID = "com.anthropic.claudefordesktop"
    static let chatgptBundleIDs = ["com.openai.codex", "com.openai.chat"]
    static let antigravityBundleID = "com.google.antigravity"
    static let appBundleID = Bundle.main.bundleIdentifier ?? TanCut.bundleID

    private var watch: Timer?

    // MARK: Status

    /// Reading availability (including opening the interview panel) never
    /// repoints external clients to the app that's doing the check.
    func refresh() {
        for app in AgentApp.allCases {
            if case .working = states[app] { continue }
            states[app] = status(of: app)
        }
    }

    private func status(of app: AgentApp) -> State {
        switch app {
        case .claude:
            if claudeExtensionInstalled, !claudeAppOff { return .connected }
            if case .waiting = states[app] { return .waiting }
            return Self.appURL(Self.claudeBundleID) == nil ? .missing : .ready
        case .chatgpt:
            if codexConnected { return .connected }
            let installed = Self.chatgptBundleIDs.contains { Self.appURL($0) != nil }
                || FileManager.default.fileExists(atPath: codexHome.path)
            return installed ? .ready : .missing
        case .claudeCode:
            if claudeCodeConnected { return .connected }
            return claudeCLI == nil ? .missing : .ready
        case .antigravity:
            if antigravityConnected { return .connected }
            return Self.appURL(Self.antigravityBundleID) == nil ? .missing : .ready
        }
    }

    static func appURL(_ bundleID: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    /// Disconnected in Tan Cut：探咔: the Claude app's extension may still be installed, but Tan Cut：探咔
    /// won't answer it (or use Claude for Magic through it) until it's connected again.
    var claudeAppOff: Bool {
        get { UserDefaults.standard.bool(forKey: "claudeAppDisconnected") }
        set { UserDefaults.standard.set(newValue, forKey: "claudeAppDisconnected") }
    }

    // MARK: Connect

    func connect(_ app: AgentApp) {
        states[app] = .working
        Task {
            do {
                switch app {
                case .claude:
                    claudeAppOff = false
                    try registrations.issue("claude-app")
                    // Installed already (and only turned off here): nothing more to do.
                    if !claudeExtensionInstalled { try connectClaude() }
                case .chatgpt: try connectCodex()
                case .claudeCode:
                    let launcher = try writeLauncher(in:supportFolder.appendingPathComponent("claude-code",isDirectory:true), from:"claude-code")
                    try await runClaudeCLI(["mcp","add","--scope","user","--transport","stdio","tancut","--","/bin/sh",launcher.path])
                    if claudeCodeRegistered(TanCut.legacyServer) {
                        try await runClaudeCLI(["mcp","remove","--scope","user",TanCut.legacyServer])
                    }
                case .antigravity: try setAntigravity(on: true)
                }
                if app == .claude, openInClaude, !claudeExtensionInstalled {
                    states[app] = .waiting
                    watchForClaude()
                } else {
                    states[app] = status(of: app)
                }
            } catch {
                states[app] = .failed((error as? ConnectError)?.message ?? error.localizedDescription)
            }
        }
    }

    func disconnect(_ app: AgentApp) {
        states[app] = .working
        MCPServer.shared.revoke(app.connectionName)
        do { try registrations.revoke(app.connectionName) }
        catch { states[app] = .failed("连接未能完全移除，请重试。"); return }
        Task {
            do {
                switch app {
                case .claude:
                    // Claude keeps its own list of extensions; Tan Cut：探咔 stops answering this one.
                    claudeAppOff = true
                case .chatgpt: try disconnectCodex()
                case .claudeCode: try await runClaudeCLI(["mcp", "remove", "--scope", "user", "tancut"])
                case .antigravity: try setAntigravity(on: false)
                }
                states[app] = status(of: app)
            } catch {
                states[app] = .failed((error as? ConnectError)?.message ?? error.localizedDescription)
            }
        }
    }

    /// Stops waiting for the person to click Install in Claude.
    func cancelWaiting() {
        watch?.invalidate()
        watch = nil
        if case .waiting = states[.claude] { states[.claude] = nil }
        states[.claude] = status(of: .claude)
    }

    /// Opens the Claude extension in Claude again (if its install box was closed).
    func reopenClaude() {
        let file = supportFolder.appendingPathComponent("tancut.mcpb")
        guard let claude = Self.appURL(Self.claudeBundleID), FileManager.default.fileExists(atPath: file.path) else { return connect(.claude) }
        NSWorkspace.shared.open([file], withApplicationAt: claude, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Notices when the person clicks Install in Claude.
    private func watchForClaude() {
        watch?.invalidate()
        let started = Date()
        watch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return t.invalidate() }
                if self.claudeExtensionInstalled || Date().timeIntervalSince(started) > 300 {
                    t.invalidate()
                    if case .waiting = self.states[.claude] { self.states[.claude] = nil }
                    self.states[.claude] = self.status(of: .claude)
                }
            }
        }
    }

    struct ConnectError: Error { let message: String }

    // MARK: The program each app starts

    var registrations: AgentRegistration { AgentRegistration(home:home) }

    private var supportFolder: URL {
        TanCut.supportDirectory(home:home).appendingPathComponent("Agents",isDirectory:true)
    }

    /// A small script that starts Tan Cut：探咔's connection program, finding Tan Cut：探咔 even if it has moved.
    /// `from` tells Tan Cut：探咔 which app is calling (so a disconnected one can be turned away).
    static func launcherScript(from: String = "",registration: URL? = nil) -> String {
        let identity = registration.map { "export TANCUT_CONNECTION=\"$(/bin/cat " + shellQuote($0.path) + " 2>/dev/null)\"" } ?? ""
        let executable = (Bundle.main.object(forInfoDictionaryKey: "CFBundleExecutable") as? String) ?? Bundle.main.executableURL?.lastPathComponent ?? "tancut"
        let binary = Bundle.main.executableURL?.path ?? "/Applications/Tan Cut.app/Contents/MacOS/\(executable)"
        return """
        #!/bin/sh
        # Starts tancut's connection for AI apps (Claude, ChatGPT's Codex).
        app=\(shellQuote(binary))
        if [ ! -x "$app" ]; then
          found=$(/usr/bin/mdfind 'kMDItemCFBundleIdentifier == "\(appBundleID)"' | /usr/bin/head -n 1)
          [ -n "$found" ] && app="$found/Contents/MacOS/\(executable)"
        fi
        [ -x "$app" ] || app="/Applications/Tan Cut.app/Contents/MacOS/\(executable)"
        \(identity)
        exec "$app" --mcp\(from.isEmpty ? "" : " --from \(from)")

        """
    }

    private static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Writes the launcher (refreshed every time, in case Tan Cut：探咔 moved) and returns its path.
    /// Share the same registration and launcher as the one-click connection.
    /// Neither the clipboard nor the client configuration receives a credential.
    func installationPrompt(for client:AgentApp) throws -> String {
        guard client == .chatgpt || client == .claudeCode else { throw MCPToolError("Unsupported client") }
        let folder = client == .chatgpt ? supportFolder : supportFolder.appendingPathComponent("claude-code",isDirectory:true)
        let launcher = try writeLauncher(in:folder,from:client.connectionName)
        let name = client == .chatgpt ? "Codex" : "Claude Code"
        let args = try CutHash.json([launcher.path])
        return ui("""
        请在这台 Mac 的 \(name) 用户配置中安装或更新 tancut MCP。使用 stdio，command 为 /bin/sh，args 为 \(args)。保留其他配置。不读取或输出凭据。若需新会话加载，请告诉我。
        连接后先用 get_context 核对项目，用 list_media(offset: 0) 检查素材。只验证连接，不修改工程。今后按需求自主选择检索范围，选区和播放头是线索，遵守我明确指定的范围。用 search_segments 查找原话，按返回的结果集和候选编号交付。
        ""","""
        Install or update the tancut MCP server in the user settings for \(name) on this Mac. Use stdio with command /bin/sh and args \(args). Preserve unrelated settings. Never read or print credentials. Tell me if a new session is needed.
        Verify the connection with get_context and list_media(offset: 0) without editing the project. On future requests choose the search scope yourself. Treat selection and playhead as hints and respect explicit limits. Use search_segments and the returned result set and candidate IDs.
        """)
    }

    private func writeLauncher(in folder: URL, from: String = "") throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("tancut-mcp")
        try registrations.issue(from)
        try Self.launcherScript(from:from,registration:registrations.file(from)).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private static var followed = false

    /// Only the primary external MCP host may update its own linked launchers.
    /// Test windows, secondary copies and the built-in CLI have no such role.
    static func canFollowMove(arguments: [String], bundle: String, enabled: Bool,
                              listeningPort: UInt16?, fromSettings: Bool) -> Bool {
        guard enabled, listeningPort == MCPServer.port,
              !arguments.contains(where: { ["--open","--selftest","--mcp"].contains($0) }) else { return false }
        return bundle == TanCut.bundleID ||
            (fromSettings && bundle == TanCut.bundleID + ".dev")
    }

    func followMove(fromSettings: Bool) {
        let server = MCPServer.shared
        guard !Self.followed, Self.canFollowMove(arguments:CommandLine.arguments,bundle:Self.appBundleID,
            enabled:server.enabled,listeningPort:server.listeningPort,fromSettings:fromSettings) else { return }
        Self.followed = true
        let fm = FileManager.default
        var launchers = [(supportFolder.appendingPathComponent("tancut-mcp"), "codex"),
                         (supportFolder.appendingPathComponent("antigravity/tancut-mcp"), "antigravity"),
                         (supportFolder.appendingPathComponent("claude-code/tancut-mcp"), "claude-code")]
        let extensions = claudeSupport.appendingPathComponent("Claude Extensions", isDirectory: true)
        for item in (try? fm.contentsOfDirectory(at: extensions, includingPropertiesForKeys: nil)) ?? [] {
            if let data = try? Data(contentsOf: item.appendingPathComponent("manifest.json")),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               json["name"] as? String == "tancut" {
                launchers.append((item.appendingPathComponent("server/tancut-mcp"), "claude-app"))
            }
        }
        for (url, from) in launchers {
            guard let now = try? String(contentsOf: url, encoding: .utf8) else { continue }
            // Migrate only launchers generated by Tan Cut：探咔 that are still linked
            // in that client's configuration. Revoked launchers are never revived.
            guard now.contains("# Starts tancut's connection for AI apps"),
                  now.contains("exec \"$app\" --mcp --from \(from)") else { continue }
            if !registrations.exists(from) {
                guard !now.contains("TANCUT_CONNECTION") else { continue }
                let linked: Bool
                switch from {
                case "codex":
                    let text = (try? String(contentsOf:codexConfig,encoding:.utf8)) ?? ""
                    let section = text.components(separatedBy:Self.codexHeader).dropFirst().first?.components(separatedBy:"\n[")[0] ?? ""
                    linked = section.contains("args = [\(Self.tomlString(url.path))]") && section.contains("command = \"/bin/sh\"")
                case "antigravity":
                    let config = antigravityServers().servers["tancut"] as? [String:Any]
                    linked = config?["args"] as? [String] == [url.path] && config?["command"] as? String == "/bin/sh"
                case "claude-app": linked = claudeExtensionInstalled && !claudeAppOff
                default: linked = false
                }
                guard linked else { continue }
                do { try registrations.issue(from) } catch { continue }
            }
            let want = Self.launcherScript(from:from,registration:registrations.file(from))
            guard now != want else { continue }
            try? want.write(to: url, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
    }

    // MARK: Antigravity (its MCP servers file)

    private var antigravityConfig: URL { home.appendingPathComponent(".gemini/config/mcp_config.json") }

    private func antigravityServers() -> (all: [String: Any], servers: [String: Any]) {
        let data = (try? Data(contentsOf: antigravityConfig)) ?? Data()
        let all = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return (all, all["mcpServers"] as? [String: Any] ?? [:])
    }

    var antigravityConnected: Bool { antigravityServers().servers["tancut"] != nil }

    /// Adds or takes out Tan Cut：探咔's entry; every other server, and anything else in the file, stays as it was.
    func setAntigravity(on: Bool) throws {
        var (all, servers) = antigravityServers()
        if on {
            let launcher = try writeLauncher(in: supportFolder.appendingPathComponent("antigravity", isDirectory: true), from: "antigravity")
            servers["tancut"] = ["command": "/bin/sh", "args": [launcher.path]]
        } else {
            servers["tancut"] = nil
        }
        servers[TanCut.legacyServer] = nil
        all["mcpServers"] = servers
        try FileManager.default.createDirectory(at: antigravityConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        let json = try JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        do { try json.write(to: antigravityConfig, options: .atomic) } catch {
            throw ConnectError(message: "Couldn't update Antigravity's settings.")
        }
    }

    // MARK: Claude (an extension)

    private var claudeSupport: URL { home.appendingPathComponent("Library/Application Support/Claude", isDirectory: true) }

    var claudeExtensionInstalled: Bool {
        let fm = FileManager.default
        let dir = claudeSupport.appendingPathComponent("Claude Extensions", isDirectory: true)
        for item in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
            let manifest = item.appendingPathComponent("manifest.json")
            if let data = try? Data(contentsOf: manifest),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               json["name"] as? String == "tancut" { return true }
        }
        // Set up by hand in Claude's settings file.
        let config = claudeSupport.appendingPathComponent("claude_desktop_config.json")
        if let data = try? Data(contentsOf: config),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           (json["mcpServers"] as? [String: Any])?["tancut"] != nil { return true }
        return false
    }

    /// The extension file: a zip holding manifest.json, an icon and the launcher.
    @discardableResult
    func makeClaudeExtension() throws -> URL {
        let fm = FileManager.default
        let stage = supportFolder.appendingPathComponent("claude-extension", isDirectory: true)
        try? fm.removeItem(at: stage)
        try fm.createDirectory(at: stage.appendingPathComponent("server"), withIntermediateDirectories: true)
        _ = try writeLauncher(in: stage.appendingPathComponent("server"), from: "claude-app")

        if let tiff = NSApp?.applicationIconImage?.tiffRepresentation(using: .none, factor: 1),
           let rep = NSBitmapImageRep(data: tiff),
           let png = Self.resized(rep, to: 256).representation(using: .png, properties: [:]) {
            try png.write(to: stage.appendingPathComponent("icon.png"))
        }
        let tools = MCPTools.definitions.compactMap { d -> [String: String]? in
            guard let name = d["name"] as? String else { return nil }
            let text = (d["description"] as? String ?? "").components(separatedBy: ". ").first ?? ""
            return ["name": name, "description": text.hasSuffix(".") ? text : text + "."]
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        var manifest: [String: Any] = [
            "manifest_version": "0.3",
            "name": "tancut",
            "display_name": TanCut.displayName,
            "version": Self.semver(version),
            "description": "Inspect media and prepare edits in Tan Cut：探咔, the editor's pre-operation desk on your Mac.",
            "long_description": "Lets an AI Agent inspect the open Tan Cut：探咔 project through its local MCP tools. It can read the timeline, list media, inspect contact sheets and exact source frames, and make reversible edits through the existing editor interaction model. Transcript, subtitle, multicam and NLE handoff workflows are being added in staged releases.",
            "author": ["name": TanCut.displayName],
            "server": [
                "type": "binary",
                "entry_point": "server/tancut-mcp",
                "mcp_config": ["command": "/bin/sh", "args": ["${__dirname}/server/tancut-mcp"]],
            ],
            "tools": tools,
            "keywords": ["video", "editing", "tancut", "media-understanding", "pre-edit"],
            "compatibility": ["platforms": ["darwin"]],
        ]
        if fm.fileExists(atPath: stage.appendingPathComponent("icon.png").path) { manifest["icon"] = "icon.png" }
        let json = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try json.write(to: stage.appendingPathComponent("manifest.json"))

        let out = supportFolder.appendingPathComponent("tancut.mcpb")
        try? fm.removeItem(at: out)
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = stage
        zip.arguments = ["-qrX", out.path, "."]
        try zip.run()
        zip.waitUntilExit()
        guard zip.terminationStatus == 0 else { throw ConnectError(message: "Couldn't make the Claude extension.") }
        return out
    }

    private func connectClaude() throws {
        let file = try makeClaudeExtension()
        guard openInClaude else { return }
        guard let claude = Self.appURL(Self.claudeBundleID) else {
            throw ConnectError(message: "The Claude app isn't on this Mac.")
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([file], withApplicationAt: claude, configuration: config)
    }

    private static func semver(_ v: String) -> String {
        var parts = v.split(separator: ".").map(String.init).filter { Int($0) != nil }
        while parts.count < 3 { parts.append("0") }
        return parts.prefix(3).joined(separator: ".")
    }

    private static func resized(_ rep: NSBitmapImageRep, to side: Int) -> NSBitmapImageRep {
        guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return rep }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
        NSGraphicsContext.current?.imageInterpolation = .high
        rep.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        return out
    }

    // MARK: ChatGPT (Codex settings)

    var codexHome: URL { home.appendingPathComponent(".codex", isDirectory: true) }
    private var codexConfig: URL { codexHome.appendingPathComponent("config.toml") }
    private static let codexHeader = "[mcp_servers.tancut]"

    var codexConnected: Bool {
        guard let text = try? String(contentsOf: codexConfig, encoding: .utf8) else { return false }
        return text.components(separatedBy: .newlines).contains { $0.trimmingCharacters(in: .whitespaces) == Self.codexHeader }
    }

    /// The config with Tan Cut：探咔's section (and any `[mcp_servers.tancut.*]` under it) taken out.
    /// Every other line is left exactly as it was.
    static func removingAgentServers(from text: String) -> String {
        let legacySection = "[mcp_servers." + TanCut.legacyServer
        var out: [String] = []
        var skipping = false
        for line in text.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("[") {
                skipping = t == codexHeader || t.hasPrefix("[mcp_servers.tancut.")
                    || t == legacySection + "]" || t.hasPrefix(legacySection + ".")
            }
            if !skipping { out.append(line) }
        }
        // Drop the blank lines left at the end.
        while let last = out.last, last.trimmingCharacters(in: .whitespaces).isEmpty { out.removeLast() }
        return out.joined(separator: "\n")
    }

    func connectCodex() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: codexHome, withIntermediateDirectories: true)
        let launcher = try writeLauncher(in: supportFolder, from: "codex")
        let existing = (try? String(contentsOf: codexConfig, encoding: .utf8)) ?? ""
        if !existing.isEmpty {
            // A copy of their settings as they were, just in case.
            let backup = codexHome.appendingPathComponent("config.toml.before-tancut")
            if !fm.fileExists(atPath: backup.path) { try existing.write(to: backup, atomically: true, encoding: .utf8) }
        }
        var text = Self.removingAgentServers(from: existing)
        if !text.isEmpty { text += "\n\n" }
        text += """
        \(Self.codexHeader)
        command = "/bin/sh"
        args = [\(Self.tomlString(launcher.path))]
        startup_timeout_sec = 30
        tool_timeout_sec = 300

        """
        try text.write(to: codexConfig, atomically: true, encoding: .utf8)
    }

    func disconnectCodex() throws {
        try registrations.revoke("codex")
        guard let existing = try? String(contentsOf: codexConfig, encoding: .utf8) else { return }
        try (Self.removingAgentServers(from: existing) + "\n").write(to: codexConfig, atomically: true, encoding: .utf8)
    }

    static func tomlString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    // MARK: Claude Code

    var claudeCodeConnected: Bool { claudeCodeRegistered("tancut") }

    private func claudeCodeRegistered(_ name:String) -> Bool {
        let file = home.appendingPathComponent(".claude.json")
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (json["mcpServers"] as? [String: Any])?[name] != nil
    }

    /// The `codex` program: the one the ChatGPT app ships, or one installed on its own.
    var codexCLI: URL? {
        let fm = FileManager.default
        for id in Self.chatgptBundleIDs {
            if let app = Self.appURL(id) {
                let c = app.appendingPathComponent("Contents/Resources/codex-cli/bin/codex")
                if fm.isExecutableFile(atPath: c.path) { return c }
            }
        }
        let h = home.path
        let known = ["\(h)/.local/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
        return known.first(where: { fm.isExecutableFile(atPath: $0) }).map { URL(fileURLWithPath: $0) }
    }

    /// The Antigravity CLI (`agy`): Google's installer puts it in ~/.local/bin, Homebrew in its own folder.
    var antigravityCLI: URL? {
        let fm = FileManager.default
        let known = ["\(home.path)/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
        return known.first(where: { fm.isExecutableFile(atPath: $0) }).map { URL(fileURLWithPath: $0) }
    }

    /// The `claude` program: on the PATH people usually have, or the one inside the Claude app.
    var claudeCLI: URL? {
        let fm = FileManager.default
        let h = home.path
        let known = ["\(h)/.local/bin/claude", "\(h)/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        if let p = known.first(where: { fm.isExecutableFile(atPath: $0) }) { return URL(fileURLWithPath: p) }
        // The copy the Claude app keeps for its Code tab: newest version first.
        let root = URL(fileURLWithPath: "\(h)/Library/Application Support/Claude/claude-code")
        let versions = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? [])
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        for v in versions {
            guard let e = fm.enumerator(at: root.appendingPathComponent(v), includingPropertiesForKeys: nil) else { continue }
            for case let u as URL in e where u.lastPathComponent == "claude" && u.path.hasSuffix("Contents/MacOS/claude") {
                if fm.isExecutableFile(atPath: u.path) { return u }
            }
        }
        return nil
    }

    private func runClaudeCLI(_ args: [String]) async throws {
        guard let cli = claudeCLI else { throw ConnectError(message: "Claude Code isn't installed.") }
        let result: (Int32, String) = await Task.detached {
            let p = Process()
            p.executableURL = cli
            p.arguments = args
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            do { try p.run() } catch { return (-1, error.localizedDescription) }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
        }.value
        guard result.0 == 0 else {
            let line = result.1.split(separator: "\n").first.map(String.init) ?? "Claude Code couldn't make the change."
            throw ConnectError(message: line)
        }
    }
}
