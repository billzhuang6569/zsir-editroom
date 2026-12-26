import Foundation
import CoreFoundation

struct AgentLane: Equatable {
    static let maxItems = 32
    static let maxLabelLength = 80
    static let maxDetailLength = 600

    enum Kind: String, Equatable { case range, marker }

    struct Item: Equatable {
        let kind: Kind
        let frame: Int
        let endFrame: Int?
        let label: String
        let detail: String?
    }

    let snapshotID: String
    let proposalID: String?
    let items: [Item]

    static func parseItems(_ raw: Any?, endFrame: Int) throws -> [Item] {
        guard let items = raw as? [[String: Any]], items.count <= maxItems else {
            throw MCPToolError(ui("标注必须是最多 \(maxItems) 项的数组。", "Provide an array of at most \(maxItems) annotations."))
        }
        return try items.enumerated().map { index, fields in
            func invalid(_ zh: String, _ en: String) -> MCPToolError {
                MCPToolError(ui("第 \(index + 1) 项标注\(zh)", "Annotation \(index + 1) \(en)"))
            }
            guard let kindName = fields["kind"] as? String, let kind = Kind(rawValue: kindName) else {
                throw invalid("的类型必须为 range 或 marker。", "must be a range or a marker.")
            }
            guard let frame = integer(fields["frame"]), frame >= 0, frame <= endFrame else {
                throw invalid("的起始帧不在时间线范围内。", "must start at an integer frame within the timeline.")
            }
            let end: Int?
            switch kind {
            case .marker:
                guard fields["endFrame"] == nil else {
                    throw invalid("是点标记，不能带结束帧。", "is a marker and cannot have an end frame.")
                }
                end = nil
            case .range:
                guard let value = integer(fields["endFrame"]), value > frame, value <= endFrame else {
                    throw invalid("必须有大于起点且未越界的结束帧。", "must end at a later integer frame within the timeline.")
                }
                end = value
            }
            guard let label = plainText(fields["label"], limit: maxLabelLength), !label.isEmpty else {
                throw invalid("需要 \(maxLabelLength) 字以内的标题。", "needs a plain-text title of up to \(maxLabelLength) characters.")
            }
            let detail: String?
            if let value = fields["detail"] {
                guard let text = plainText(value, limit: maxDetailLength) else {
                    throw invalid("的说明必须为 \(maxDetailLength) 字以内的纯文本。", "needs a plain-text detail of up to \(maxDetailLength) characters.")
                }
                detail = text.isEmpty ? nil : text
            } else {
                detail = nil
            }
            return Item(kind: kind, frame: frame, endFrame: end, label: label, detail: detail)
        }
    }

    private static func integer(_ raw: Any?) -> Int? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
        return value as? Int
    }

    private static func plainText(_ raw: Any?, limit: Int) -> String? {
        guard let text = raw as? String, text.count <= limit,
              text.unicodeScalars.allSatisfy({ scalar in
                  !CharacterSet.controlCharacters.contains(scalar) || scalar == "\n" || scalar == "\t"
              }) else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
