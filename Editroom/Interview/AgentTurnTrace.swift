import Foundation

/// Session-only receipt. Keep a bounded subset of public tool I/O, never CLI logs,
/// internal prompts, private reasoning, file paths from the catalog or project data.
struct AgentTurnTrace: Encodable {
    struct Call:Encodable { let name:String, detail:String }
    private(set) var calls:[Call] = []
    private(set) var truncated = false
    private var remaining = 32000
    var answer = ""
    var model:String?
    var elapsed:Double = 0
    var retries = 0
    var ready:Double?
    var firstTool:Double?
    var acknowledged:Double?
    private enum CodingKeys:String,CodingKey { case calls,truncated,answer,model,elapsed,retries,ready,firstTool,acknowledged }

    mutating func add(_ name:String, _ args:[String:Any], _ response:[String:Any]?) {
        guard calls.count < 100 else { truncated = true; return }
        var lines:[String] = []
        if response == nil { lines.append("×") }
        if let result = response, name == "search_segments" || name == "search_content" || name == "get_content" {
            let page = result["passages"] ?? result["items"]
            for row in (page as? [[String:Any]] ?? []) + (result["otherPassages"] as? [[String:Any]] ?? []) {
                if let text = row["text"] as? String {
                    let keys = ["first","last","candidateID"].compactMap { row[$0] as? String }
                    lines.append((keys.isEmpty ? "" : keys.joined(separator:"…")+"  ")+text)
                }
            }
        } else if name == "present_segments" {
            lines += args["candidateIDs"] as? [String] ?? []
            for row in args["ranges"] as? [[String:Any]] ?? [] {
                lines.append(["first","last","reason"].compactMap { row[$0] as? String }.joined(separator:"  "))
            }
        }
        let full = lines.joined(separator:"\n")
        let detail = String(full.prefix(remaining))
        remaining -= detail.count
        if detail != full { truncated = true }
        calls.append(Call(name:name,detail:detail))
    }
}
