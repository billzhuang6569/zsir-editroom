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
    var sourceStartFrame: Int64? = nil
    var sourceEndFrame: Int64? = nil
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
                case "constant_speed":
                    severity = .warning
                    message = "变速片段需要目标 NLE 重新解释时间映射。"
                    recovery = "导入后核对源入点、出点和播放速度。"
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
                case "captions":
                    severity = .warning
                    message = "字幕轨需要按目标 NLE 的字幕或透明叠层路径重新建立。"
                    recovery = "同时交接字幕文件或透明字幕中间片，并在目标 NLE 核对样式。"
                case "title":
                    severity = .warning
                    message = "原生标题样式需要目标 NLE 重新建立。"
                    recovery = "交接标题文字和样式参数，或先渲染为带 alpha 的中间片。"
                case "transform", "effects":
                    severity = .warning
                    message = "画面变换或效果参数可能无法在交换格式中逐项保留。"
                    recovery = "查看损失报告，在目标 NLE 复核效果，必要时渲染中间片。"
                case "offline_media":
                    severity = .error
                    message = "源媒体当前离线，不能保证目标 NLE 能重新连接。"
                    recovery = "先重链接素材，再生成交接包。"
                case "audio_stream_unavailable":
                    severity = .error
                    message = "片段指定的源音轨不可用，或无法在原文件中核验。"
                    recovery = "请重链接素材或为片段选择可用音轨。"
                case "audio_stream_selection":
                    severity = .error
                    message = "当前 NLE 交接格式无法保留此多音轨素材的音轨选择。"
                    recovery = "先导出视频或 WAV，以保留实际选中的音轨。"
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
        let status = errors > 0 ? "blocked" : warnings > 0 ? "needs_acceptance" : "ready"
        return ZsirHandoffReport(schema: ZsirHandoffReport.schema, profile: profile, projectID: projectID,
                                 status: status,
                                 issues: issues, clipCount: clips.count, errorCount: errors, warningCount: warnings)
    }

    private static func severityRank(_ severity: ZsirHandoffIssue.Severity) -> Int {
        switch severity { case .info: 0; case .warning: 1; case .error: 2 }
    }
}
