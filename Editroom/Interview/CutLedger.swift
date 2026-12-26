import Foundation

struct CutRequest {
    let author: String
    let tool: String
    let operation: String
    let fingerprint: String

    var key: String { CutHash.text("\(author.utf8.count):\(author):\(operation)") }
    static func local(_ tool: String, _ fingerprint: String) -> Self {
        Self(author: "tancut", tool: tool, operation: UUID().uuidString, fingerprint: fingerprint)
    }
}

struct CutReceipt: Codable, Identifiable, Equatable {
    let id: String
    let author: String
    let tool: String
    let operation: String
    let fingerprint: String
    let sourceSlot: String
    let slot: String
    let before: Int
    let after: Int
    let sequence: Int
    let frames: Int
    let count: Int
    let warnings: [String]
    let draftKey: String?
    let recorded: Date
    var run: InterviewProof?

    var displayAuthor: String {
        switch author.split(separator:".").first {
        case "codex": return "Codex"
        case "claude-code": return "Claude Code"
        case "claude-app": return "Claude"
        case "antigravity": return "Antigravity"
        case "tancut", TanCut.legacyDisplayName[...]: return TanCut.displayName
        default: return "外部 Agent"
        }
    }

    var json: [String:Any] {
        ["roundID": id, "author":author,"tool":tool,"operationID":operation,"sourceSlot":sourceSlot,
         "timelineSlot":slot,"baseRevision":before,"revision":after,"sequence":sequence,"totalFrames":frames,
         "count":count,"warnings":warnings,"verifiedStructure":true]
    }
}

struct InterviewProof: Codable, Equatable {
    var version: String
    var digest: String
    var backend: String
    var model: String?
    var tools: [String]
    var milliseconds: Int
    var references: [String]
}

struct CutRound: Codable, Equatable {
    let id: String
    let newTimeline: Bool
    let title: String
    let slot: String
    let parent: String
    let before: Data?
    let after: Data
    var placement: StoredAgentPlacement? = nil
    var undone: Bool = false
    var guardRevision: Int
    var guardPool: Int
    var lastChange: Int

    /// A parked edit contains no original media, paths, or full shared library.
    static func pack(_ p: Project) throws -> Data {
        var edit = p
        edit.usePool(of: Project())
        return try (JSONEncoder().encode(edit) as NSData).compressed(using: .lzfse) as Data
    }

    static func unpack(_ d: Data, pool: Project) throws -> Project {
        let bytes = try (d as NSData).decompressed(using: .lzfse) as Data
        var result = try JSONDecoder().decode(Project.self, from: bytes)
        result.usePool(of: pool)
        return result
    }
}

struct CutLedger: Codable, Equatable {
    var version = 1
    var projectID = "prj_" + UUID().uuidString
    var sequence = 0
    var revisions: [String:Int] = [:]
    var poolRevision = 0
    var results: [String:CutReceipt] = [:]
    var applications: [String:String] = [:]
    var rounds: [String:CutRound] = [:]
    var locks: [String:Set<UUID>] = [:]
    var subtitleLocks: Set<String> = []

    var recent: [CutReceipt] {
        Array(results.values.sorted { $0.sequence > $1.sequence }.prefix(200))
    }

    func replay(_ request: CutRequest) throws -> CutReceipt? {
        guard !request.operation.isEmpty, request.operation.utf8.count <= 256 else {
            throw MCPToolError("operationID 不可为空或过长。")
        }
        guard let hit = results[request.key] else { return nil }
        guard hit.tool == request.tool, hit.fingerprint == request.fingerprint else {
            throw MCPToolError("idempotency_conflict：此操作编号已用于另一项请求。")
        }
        return hit
    }

    mutating func advance(_ slot: String) {
        sequence += 1
        revisions[slot, default:0] += 1
    }

    func checkLocks(_ old: Project, _ next: Project, slot: String) throws {
        let tracks = old.videoTracks + old.audioTracks
        let protected = Set(tracks.filter(\.locked).map(\.id))
        let ids = locks[slot] ?? []
        if !protected.isEmpty || !ids.isEmpty {
            let applies: (Clip) -> Bool = { protected.contains($0.trackID) || ids.contains($0.id) }
            let first = old.clips.filter(applies)
            let second = next.clips.filter(applies)
            guard first == second, tracks.filter(\.locked).allSatisfy({ next.track($0.id) == $0 }) else {
                throw MCPToolError("locked_object：请先由剪辑师解锁轨道或片段。")
            }
        }
        guard next.preservesCaptionLocks(comparedTo:old) else { throw MCPToolError("locked_object：字幕轨已锁定。") }
        if subtitleLocks.contains(slot) {
            guard old.captions == next.captions, old.captionFixes == next.captionFixes,
                  old.captionOrder == next.captionOrder, old.captionAlternates == next.captionAlternates, old.contentStyles == next.contentStyles,
                  old.timelineBreaks == next.timelineBreaks, old.sourceBreaks == next.sourceBreaks,
                  old.captionSplits == next.captionSplits, old.captionedClips == next.captionedClips else {
                throw MCPToolError("locked_object：字幕已锁定。")
            }
        }
    }
}

enum CutInterruption { case beforeReplace, afterReplace }

/// Only an already decoded and verified snapshot can become the replacement file.
/// Keep it in the same directory as the authority, so commit is one rename.
struct PreparedCutFile {
    let temporary: URL
    let destination: URL
    let diskIdentity: String?
    let stagedIdentity: String

    static func identity(_ url: URL) -> String? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return "\(a[.systemFileNumber] ?? ""):\(a[.size] ?? ""):\((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
    }

    static func stage(_ snapshot: SavedDocument, url: URL, named: Bool) throws -> Self {
        let old = identity(url)
        var file = snapshot
        if named { file.project.stampRelativePaths(projectDir: url.deletingLastPathComponent()) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]
        let data = try encoder.encode(file)
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".tancut-\(UUID().uuidString).pending")
        do {
            try data.write(to: tmp, options: .withoutOverwriting)
            let recovered = try JSONDecoder().decode(SavedDocument.self, from: Data(contentsOf: tmp))
            guard recovered == file, recovered.library?.valid == true else { throw MCPToolError("暂存文件回读不符，原文件未变。") }
            try backupLegacy(url)
            guard let staged = identity(tmp) else { throw MCPToolError("暂存文件已不可用。") }
            return Self(temporary: tmp, destination: url, diskIdentity: old,stagedIdentity:staged)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }

    private struct Header:Decodable {
        let version:Int
        let ledger:Bool
        enum CodingKeys:CodingKey { case version, edits }
        init(from decoder:Decoder) throws {
            let container = try decoder.container(keyedBy:CodingKeys.self)
            version = try container.decode(Int.self,forKey:.version)
            ledger = container.contains(.edits)
        }
    }

    /// Keep the exact old bytes beside both named projects and recovery files.
    /// A backup from an unrelated, previously moved project must never be reused.
    static func backupLegacy(_ url: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath:url.path) else { return }
        let data = try Data(contentsOf:url,options:.mappedIfSafe)
        let header = try JSONDecoder().decode(Header.self,from:data)
        guard header.version <= SavedDocument.currentVersion else {
            throw MCPToolError(ui("请用新版打开这个项目，原文件已保留。","Open this project in a newer version. Original preserved."))
        }
        guard header.version < SavedDocument.currentVersion || !header.ledger else { return }
        _ = try JSONDecoder().decode(SavedDocument.self,from:data)
        let suffix = header.ledger ? "v46a-backup" : "v45-backup"
        var index = 1
        while true {
            let backup = url.appendingPathExtension(suffix + (index == 1 ? "" : "-\(index)"))
            if fm.fileExists(atPath:backup.path) {
                if try Data(contentsOf:backup,options:.mappedIfSafe) == data { return }
                index += 1
                continue
            }
            try data.write(to:backup,options:.withoutOverwriting)
            guard try Data(contentsOf:backup,options:.mappedIfSafe) == data else {
                throw MCPToolError(ui("备份校验失败，原文件已保留。","Backup verification failed. Original preserved."))
            }
            return
        }
    }

    static func save(_ document:SavedDocument,to url:URL,named:Bool = false) throws {
        let staged = try stage(document,url:url,named:named)
        defer { try? FileManager.default.removeItem(at:staged.temporary) }
        try staged.replace()
    }

    static func clearRecovery(_ url:URL) {
        do {
            try backupLegacy(url)
            try FileManager.default.removeItem(at:url)
        } catch {
            // Never remove an unverified or newer recovery file.
        }
    }

    func replace() throws {
        guard Self.identity(temporary) == stagedIdentity else { throw MCPToolError("暂存文件已变化。") }
        guard Self.identity(destination) == diskIdentity else { throw MCPToolError("stale：磁盘工程已变化，请重新打开。") }
        guard rename(temporary.path, destination.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
