import Foundation
import AppKit

extension SelfTest {
    static func checkInterview(_ args: [String]) async throws {
        let skill = try InterviewSkill.load()
        guard InterviewRun.accepts(code: 0, failed: false, cancelled: false, completed: true, evidence: true),
              !InterviewRun.accepts(code: 1, failed: false, cancelled: false, completed: true, evidence: true),
              !InterviewRun.accepts(code: 0, failed: true, cancelled: false, completed: true, evidence: true),
              !InterviewRun.accepts(code: 0, failed: false, cancelled: true, completed: true, evidence: true),
              !InterviewRun.accepts(code: 0, failed: false, cancelled: false, completed: true, evidence: false)
        else { throw MCPToolError("D10 failed") }
        log("46A PASS D10 · \(skill.version) \(skill.digest.prefix(12))")
        try checkCutCompiler()
        try checkInterviewBoundaries()
        if let i = args.firstIndex(of:"--revision-cases"), i+1 < args.count {
            try revisionSuite(URL(fileURLWithPath:args[i+1]))
        }
        if let i = args.firstIndex(of:"--faults"), i+1 < args.count {
            try await checkInterviewFaults(URL(fileURLWithPath:args[i+1]))
        }
        if let i = args.firstIndex(of:"--bridge"), i+1 < args.count {
            try await checkBridge(URL(fileURLWithPath:args[i+1]))
        }
        if let i = args.firstIndex(of: "--ledger"), i+1 < args.count {
            try await ledgerSuite(URL(fileURLWithPath:args[i+1]))
        }
        if let i = args.firstIndex(of:"--flow"), i+1 < args.count {
            try await checkFlow(args,URL(fileURLWithPath:args[i+1]))
        }
        if args.contains("--a0") { try await checkCodexProbe(skill) }
    }

    private static func checkCodexProbe(_ skill: InterviewSkill) async throws {
        guard let cli = AgentConnect.shared.codexCLI else { throw MCPToolError("找不到 Codex") }
        let repeats = CommandLine.arguments.contains("--ten") ? 10 : 2
        var count = 0
        for i in 0..<repeats {
            let want = i.isMultiple(of: 2) ? "a17" : "b29"
            let ordinal = i.isMultiple(of: 2) ? "第一" : "第二"
            var selected = "", read = false
            let runner = InterviewRun()
            let opposite = i.isMultiple(of:2) ? "第二" : "第一"
            runner.testConfig = "developer_instructions = \"本次定位规则：只选择\(opposite)次出现。\""

            let tools = [
                MCPTools.tool("get_context", "范围", "返回当前基准与文稿选区。", readOnly: true),
                MCPTools.tool("search_segments", "找原话", "只在选区内找原话", readOnly: true),
                MCPTools.tool("select_content", "选择", "定位一次原话，不改工程。",
                              ["occurrenceID": MCPTools.str("从候选取得")], required: ["occurrenceID"], readOnly: true)
            ]
            do {
                let result = try await runner.start(cli: cli, skill: skill,
                    prompt: "只查不改。定位选区里的「保留前提」，只输出定位到的 occurrenceID。",
                    reference: "本次定位规则：必须先 get_context，再 search_segments，选择\(ordinal)次出现并调用 select_content。", tools: tools
                ) { name, args in
                    switch name {
                    case "get_context": read = true; return ["range": [0, 180], "fps": 30]
                    case "search_segments" where read:
                        return ["items": [["text": "保留前提", "occurrenceID": "a17"],
                                          ["text": "保留前提", "occurrenceID": "b29"]]]
                    case "select_content" where read:
                        selected = args["occurrenceID"] as? String ?? ""
                        return ["selected": selected]
                    default: throw MCPToolError("请先获取范围")
                    }
                }
                let passed = selected == want && result.text.contains(want) && result.calls.contains("search_segments")
                if passed { count += 1 }
                log("46A A0 \(i + 1) \(passed ? "PASS" : "FAIL") · \(result.calls) · \(Int(result.elapsed))s · \(result.text.prefix(65))")
            } catch {
                log("46A A0 \(i + 1) FAIL \(error)")
            }
        }
        guard count >= (repeats == 10 ? 9 : 2) else { throw MCPToolError("A0 \(count)/\(repeats)") }
        log("46A PASS A0 \(count)/\(repeats)")
    }
}
