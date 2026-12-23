import Foundation

/// An explicit whole-clip placement can be previewed without a transcript or
/// a model call. It always needs a separate confirmation of the visible time.
struct AgentReferenceInsert {
    let id = UUID()
    let context:AgentTurnContext
    let edit:ContentEdit
    private let files:[UUID:MediaStore.FileStamp]
    var time:String { Timecode.full(edit.start,fps:context.fps) }
    var title:String { ui("插到 \(time)","Insert at \(time)") }
    var detail:String {
        let count = context.references.count
        let length = String(format:"%.1f",edit.duration)
        let first = count == 1
            ? ui("在 \(time) 插入这段素材，时长 \(length) 秒。","Insert this \(length) s clip at \(time).")
            : ui("按引用顺序插入 \(count) 段到 \(time)，共 \(length) 秒。","Insert \(count) clips at \(time) in mention order (\(length) s).")
        return edit.ripple ? first + ui("后面的内容会顺移。"," Later clips will move forward.") : first
    }

    static func requested(_ instruction:String) -> Bool {
        let text = instruction.lowercased().filter { !$0.isWhitespace }
        let clips = #"@ref[0-9]+(?:(?:和|与|、|，|,|and)?@ref[0-9]+)*"#
        let cn = #"^(?:麻烦|请)?(?:帮我)?(?:把|将)?"# + clips +
            #"(?:这几段|这段素材|整段|全部)?(?:按顺序|依次)?(?:放到|放在|插到|插入到?|加到|复制到|接到)(?:时间线)?(?:当前|现在的)?(?:光标|播放头|这里)(?:位置|处)?[。！!]*$"#
        let en = #"^(?:please)?(?:add|insert|copy|place|put)"# + clips +
            #"(?:inorder)?(?:at|to)(?:the)?(?:current)?(?:playhead|cursor)[.!]*$"#
        return text.range(of:cn,options:.regularExpression) != nil || text.range(of:en,options:.regularExpression) != nil
    }

    @MainActor init(_ context:AgentTurnContext,on m:EditorModel) throws {
        self.context = context
        let project = m.project
        var parts:[ContentEdit.Part] = []
        let selected = Set(context.references.compactMap { $0.clip?.id })
        for ref in context.references {
            try ref.checked(in:project)
            guard ref.kind != .image else {
                throw MCPToolError(ui("请用音频或视频插入，图片可从素材面板拖入。","Mention video or audio. Drag stills from the library."))
            }
            if let clip = ref.clip {
                // Copy this occurrence, not every other lane at the same time.
                // A named video carries its linked sound unless named separately.
                var source = project
                let linked = project.linked([clip.id])
                source.clips = project.clips.filter { c in
                    c.id == clip.id || (clip.kind == .video && c.kind == .audio && linked.contains(c.id) && !selected.contains(c.id))
                }
                guard m.edits.locks[context.stamp.slot]?.isDisjoint(with:source.clips.map(\.id)) != false else {
                    throw MCPToolError(ui("选段包含已保护的片段。","The selection includes a protected clip."))
                }
                parts.append(.init(selection:.init(assetID:nil,start:clip.start,end:clip.end),source:source))
            } else {
                parts.append(.init(selection:.init(assetID:ref.assetID,start:0,end:ref.duration)))
            }
        }
        edit = try ContentEdit(project,parts:parts,at:context.playhead)
        files = m.media.playbackStamps
        try validate(on:m)
    }

    @MainActor func validate(on m:EditorModel) throws {
        try m.validateCutStamp(context.stamp)
        for ref in context.references { try ref.checked(in:m.project) }
        try m.checkContentMedia(edit,in:m.project)
        let ids = Set(edit.clips.compactMap(\.assetID))
        try m.requireInterviewMedia(ids)
        for id in ids {
            guard let before = files[id], let asset = m.project.asset(id),
                  MediaStore.FileStamp(asset.url.path) == before else { throw AgentReference.stale }
        }
    }
}
