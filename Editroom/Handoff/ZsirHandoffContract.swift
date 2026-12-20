import Foundation

enum ZsirNLEProfile: String, Codable, CaseIterable {
    case finalCutPro = "final_cut_pro"
    case davinciResolve = "davinci_resolve"
    case premierePro = "premiere_pro"
}

struct ZsirHandoffClipSnapshot: Codable, Equatable, Hashable {
    let id: String
    let startFrame: Int64
    let endFrame: Int64
    let lossFlags: [String]
}

struct ZsirHandoffIssue: Codable, Equatable, Hashable {
    enum Severity: String, Codable { case info, warning, error }
    let clipID: String?
    let code: String
    let severity: Severity
    let message: String
    let recovery: String
}

struct ZsirHandoffReport: Codable, Equatable {
    static let schema = "zsir.handoff-report.v1"
    let schema: String
    let profile: ZsirNLEProfile
    let projectID: String
    let status: String
    let issues: [ZsirHandoffIssue]
    let clipCount: Int
    let errorCount: Int
    let warningCount: Int
}

enum ZsirHandoffPlanner {
    static func report(projectID: String, profile: ZsirNLEProfile, clips: [ZsirHandoffClipSnapshot]) -> ZsirHandoffReport {
        var issues: [ZsirHandoffIssue] = []
        for clip in clips {
            for flag in clip.lossFlags {
                let severity: ZsirHandoffIssue.Severity
                let message: String
                let recovery: String
                switch flag {
                case "speed_ramp":
                    severity = .error
                    message = "速度坡度需要目标 NLE 的专用时间映射，交换格式无法保证逐帧一致。"
                    recovery = "先渲染为中间片，或在目标 NLE 重新建立速度坡度。"
                case "reversed":
                    severity = profile == .finalCutPro ? .warning : .error
                    message = "倒放片段的方向需要目标 NLE 重新解释。"
                    recovery = "保留原素材并在目标 NLE 复核倒放，必要时生成倒放中间片。"
                case "freeze":
                    severity = .warning
                    message = "定格的实现方式在不同 NLE 之间存在差异。"
                    recovery = "在目标 NLE 检查定格帧和持续时长。"
                case "transition_in":
                    severity = .warning
                    message = "转场参数需要目标 NLE 重新映射。"
                    recovery = "导出后检查转场类型、中心点和持续帧数。"
                case "linked_clip":
                    severity = .info
                    message = "音视频链接将通过目标 NLE 的片段关系恢复。"
                    recovery = "导入后确认音画仍然成组移动。"
                default:
                    severity = .warning
                    message = "存在目标 NLE 未知的扩展属性。"
                    recovery = "查看导出清单并人工复核该片段。"
                }
                issues.append(ZsirHandoffIssue(clipID: clip.id, code: flag, severity: severity, message: message, recovery: recovery))
            }
        }
        issues.sort {
            if $0.severity != $1.severity { return severityRank($0.severity) > severityRank($1.severity) }
            return ($0.clipID ?? "") < ($1.clipID ?? "")
        }
        let errors = issues.filter { $0.severity == .error }.count
        let warnings = issues.filter { $0.severity == .warning }.count
        return ZsirHandoffReport(schema: ZsirHandoffReport.schema, profile: profile, projectID: projectID,
                                 status: errors == 0 ? "ready_with_review" : "blocked",
                                 issues: issues, clipCount: clips.count, errorCount: errors, warningCount: warnings)
    }

    private static func severityRank(_ severity: ZsirHandoffIssue.Severity) -> Int {
        switch severity { case .info: 0; case .warning: 1; case .error: 2 }
    }
}
