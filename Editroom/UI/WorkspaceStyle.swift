import SwiftUI
import AppKit

/// UI language is independent of the language spoken in the recording.
enum UIStrings {
    static let languageKey = "editorLanguage"
    static var locale:Locale { Locale(identifier:english ? "en" : "zh-Hans") }
    static var english: Bool {
        let choice = UserDefaults.standard.string(forKey: languageKey) ?? "system"
        if choice != "system" { return choice == "en" }
        return Locale.preferredLanguages.first?.hasPrefix("en") == true
    }
}

@inline(__always) func ui(_ zh: String, _ en: String) -> String { UIStrings.english ? en : zh }

extension UIStrings {
    /// Protocol codes stay stable for MCP and retries. Convert them only at a
    /// human-facing boundary. Never feed these strings back into command routing.
    static func notice(_ raw:String, english:Bool = UIStrings.english) -> String {
        func say(_ zh:String,_ en:String) -> String { english ? en : zh }
        let parts = raw.split(separator:"：",maxSplits:1,omittingEmptySubsequences:false)
        let code = parts.first.map(String.init) ?? raw
        let detail = parts.count == 2 ? String(parts[1]) : nil
        if raw.hasPrefix("missing_proper_noun ") {
            let word = String(raw.dropFirst("missing_proper_noun ".count))
            return say("译文遗漏了「\(word)」，请核对后重试。","The translation is missing “\(word)”. Review and retry.")
        }
        switch code {
        case "stale_translation": return say("原稿已变化，请重新翻译。","The source changed. Translate again.")
        case "stale_marks","invalid_source_range": return say("素材或入出点已变化，请回到素材区重新标记。","The source or range changed. Mark in and out again in Media.")
        case "stale_selection","scope_mismatch": return say(detail ?? "选区已变化，请重新选择。","The selection changed. Select the intended range again.")
        case "stale","stale_request","stale_recognition": return say(detail ?? "时间线已变化，请核对后重试。","The timeline changed. Check the current edit before retrying.")
        case "locked_object": return say(detail ?? "目标已锁定，请先解锁。","Check locked tracks and protected ranges before editing.")
        case "locked": return say(detail ?? "剪辑已变更，请先核对后续修改。","There are newer edits. Review them before undoing this change.")
        case "must_keep_missing": return say(detail ?? "选段缺少必留原话，请换一处。","Choose a complete quote with all required words, conditions and numbers.")
        case "unsupported_mapping": return say(detail ?? "无法准确定位原话，请重新选择。","Choose a continuous range of original speech at normal speed.")
        case "unknown_candidate": return say(detail ?? "请从本次候选中选择。","Select one of the current matches.")
        case "offline_media": return say(detail ?? "素材离线，请先重新链接。","Original media is offline or has changed. Relink and check the source.")
        case "idempotency_conflict": return say("该操作已关联其他请求，请重新发起。","This action belongs to another request. Send a new request.")
        case "pending_recovery","manifest_readback_failed","gain_readback_failed","style_readback_failed","source_readback_failed","recognition_not_installed","translation_not_installed":
            return say(detail ?? "未能核对保存结果，请先重新打开检查，避免重复写入。","The saved result could not be verified. Reopen it and check before retrying.")
        case "duration_exceeded": return say(detail ?? "选段超时，请缩短一段。","Shorten a segment to fit the requested duration.")
        case "invalid_action","invalid_action_state": return say("无法核对这次操作，请明确要更改的对象。","Specify the target and action so the edit can be verified.")
        case "job_in_progress": return say("字幕任务正在运行，请等它完成或先停止。","Wait for the current caption job to finish or stop it first.")
        case "no_timed_words","invalid_word_boundary": return say("未找到可定位的原话，请检查音轨并重新识别。","No usable word timings. Check the audio and transcribe it again.")
        case "manual_corrections_present": return say("此处有手动改字，请在字幕中核对差异。","Review the existing manual corrections in Captions.")
        case "invalid_paragraph": return say("找不到指定段落，请核对文稿段号。","Check the paragraph number in Content.")
        case "missing_codex": return say("未连接 Codex，请在设置中检查本机工具。","Check the Codex CLI connection in Settings.")
        case "target_english_required": return say("未返回英文译文，请重试。","The response was not in English. Try again.")
        case "target_chinese_required": return say("未返回中文译文，请重试。","The response was not in Chinese. Try again.")
        case "translation_too_short": return say("原句时长不足以放下这些译条，请合并后重试。","These translated cues need more time. Merge adjacent lines and retry.")
        case "empty_translation","incomplete_translation","invalid_translation","invalid_translation_shape","coverage_mismatch","missing_translation","invalid_draft_translation","submit_translation":
            return say("译文没有完整对应原句。已保留原稿，请重新翻译。","The translation did not cover the original lines. The source was kept. Retry translation.")
        case "no_review","invalid_review","incomplete_review","incomplete_boundaries","invalid_review_choice","review_changed_source","submit_review":
            return say("复核结果不完整，已保留本机断句。","The review could not be verified. Local sentence breaks were kept.")
        default: return raw
        }
    }
}

enum WorkspaceMotion {
    static var immediate: Bool {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return true }
        switch NSApp?.currentEvent?.type {
        case .keyDown, .keyUp, .flagsChanged, .leftMouseDragged, .scrollWheel: return true
        default: return false
        }
    }
    static func control(_ on: Bool = true) -> Animation? { immediate ? nil : .easeOut(duration: on ? WorkspaceTokens.Duration.stateChange : WorkspaceTokens.Duration.stateExit) }
    static var panel: Animation? { immediate ? nil : .timingCurve(0.23, 1, 0.32, 1, duration: WorkspaceTokens.Duration.panel) }
    static let followDuration = WorkspaceTokens.Duration.follow
    static var follow: Animation? { immediate ? nil : .easeInOut(duration: followDuration) }
    static var overlay: Animation? { immediate ? nil : .easeOut(duration: WorkspaceTokens.Duration.overlay) }
}

struct WorkspaceLabel: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: WorkspaceTokens.TypeSize.support, weight: .medium)).foregroundStyle(Theme.textDim)
            .lineLimit(1).truncationMode(.middle)
    }
}


/// Change the target synchronously. Only fade the incoming surface, so an
/// outgoing editor can never receive keys or be read over a newly focused page.
struct WorkspaceReveal:ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var ready = false
    func body(content:Content) -> some View {
        content.opacity(ready || reduce ? 1 : 0)
            .onAppear {
                withAnimation(reduce ? nil : WorkspaceMotion.panel) { ready = true }
            }
    }
}
