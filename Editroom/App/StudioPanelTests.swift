import AppKit
import SwiftUI

extension SelfTest {
    static func verifyCaptionRetry(_ p:Project) throws {
        guard let i = p.clips.firstIndex(where:{($0.captionSheet?.count ?? 0) >= 3}),
              let raw = p.clips[i].captionSheet else { throw MCPToolError("No test captions") }
        var mine = raw
        mine[0].revise("人工保留")
        mine[1].hidden = true
        var other = raw
        other[0].revise("新识别文本")
        other[0].edited = nil
        let words = raw.flatMap(\.words)
        let stable = SpeechCue.reconcile(raw,prior:mine,raw:words)
        try verifyStudio(stable == mine,"matched edits and hidden rows survive a new take")
        let compared = SpeechCue.reconcile(other,prior:mine,raw:words)
        let repeated = SpeechCue.reconcile(other,prior:compared,raw:other.flatMap(\.words))
        try verifyStudio(compared == repeated && compared[0].shown == "人工保留" && compared[0].proposal?.suggested.first?.shown == "新识别文本",
                         "retries keep the manual text and exactly one suggestion")
        var staged = p
        staged.clips[i].captionSheet = repeated
        let reopened = try JSONDecoder().decode(Project.self,from:JSONEncoder().encode(staged))
        guard let item = reopened.captionDifferences.first else { throw MCPToolError("No comparison after reopen") }
        var selected = reopened
        try verifyStudio(selected.resolveDifference(item,accept:true) && !selected.resolveDifference(item,accept:false) &&
                         selected.clips[i].captionSheet?[0].shown == "新识别文本" && selected.clips[i].captionSheet?[1].hidden == true,
                         "accept just one difference and reject stale comparison")
        let e = EditorModel(slot:UUID().uuidString,background:true)
        defer { e.forgetSlot() }
        e.mutate { $0 = reopened }
        e.resolveCaptionDifference(item,accept:false)
        try verifyStudio(e.project.captionDifferences.isEmpty && e.project.clips[i].captionSheet == mine,"keep edit without resurrecting hidden cues")
        e.undo()
        try verifyStudio(e.project.captionDifferences == [item],"one undo restores comparison")
        var joined = other
        joined[0].words += joined[1].words
        joined.remove(at:1)
        let grouped = SpeechCue.reconcile(joined,prior:mine,raw:words)
        try verifyStudio(grouped.first?.proposal?.keys.count == 2 && grouped.count == mine.count,"one-to-many conflict preserves hand breaks")
        var stale = CaptionLayout.blocks(p){ _ in nil }[0]
        stale.cueKey = "missing-key"
        selected.setCaptionText(stale,to:"changed")
        try verifyStudio(selected.captionFixes == p.captionFixes,"stale sheet key does not write a legacy correction")
    }

    static func verifyTranslation(_ m:EditorModel,dir:URL) async throws {
        let p = m.project
        let plan = try CaptionTranslationPlan(p,language:"en",updating:nil) { _ in nil }
        guard let first = plan.batches.first, let original = p.captions else { throw MCPToolError("missing batch") }
        let lines = ["Today we’re editing.","Please keep the next line.","Once we added Claude Code to SkillHub,","efficiency improved by 3.5%."]
        try verifyStudio(first.count == lines.count,"one source window per verified line")
        let raw:[[String:Any]] = zip(first,lines).map { unit,line in ["ids":[unit.key],"parts":[line]] }
        var invalid = raw
        invalid[invalid.count-1]["parts"] = ["Efficiency improved by 35%."]
        let changed = try? CaptionTranslationPlan.validate(invalid,batch:first,language:"en")
        let short = try? CaptionTranslationPlan.validate(Array(raw.dropLast()),batch:first,language:"en")
        try verifyStudio(changed == nil && short == nil,"translation rejects quantity changes and missing coverage")
        let verified = try CaptionTranslationPlan.validate(raw,batch:first,language:"en")
        let next = try plan.install([verified],in:p)
        let translated = CaptionLayout.blocks(next,track:plan.target.id) { _ in nil }
        try verifyStudio(translated.map(\.text) == lines && translated.allSatisfy{$0.review != "changed-source"} &&
            next.captions == p.captions && next.clips[1].captionSheet == p.clips[1].captionSheet, "translation to independent third lane")
        var changedCopy = next
        changedCopy.setCaptionText(translated[0],to:"We edit today.")
        let originals = CaptionLayout.blocks(changedCopy,track:original.id) { _ in nil }
        changedCopy.setCaptionText(originals[0],to:"我们明天做剪辑")
        changedCopy.setCaptionText(originals[1],to:"下一句要改")
        let retry = try CaptionTranslationPlan(changedCopy,language:"en",updating:plan.target.id) { _ in nil }
        try verifyStudio(retry.units.map(\.key) == ["u2"] && retry.retained == 1, "only changed translation selected, manual edits retained")
        let changedReview = CaptionReadiness(CaptionLayout.blocks(changedCopy,track:plan.target.id) { _ in nil })
        let updatePack = try CaptionDelivery(changedCopy,projectID:"review"){_ in nil}
        try verifyStudio(changedReview.changed == 1 && changedReview.manual == 1 && changedReview.missing == 0 &&
                         updatePack.package.losses.contains { $0.contains(changedReview.warning ?? "absent") },
                         "manual and machine translation reviews reach the delivery report")
        var split = next
        _ = try split.splitCue(originals[0],value:originals[0].text,caret:2)
        let splitPlan = try CaptionTranslationPlan(split,language:"en",updating:plan.target.id) { _ in nil }
        let splitRows = CaptionLayout.blocks(split,track:plan.target.id){_ in nil}
        try verifyStudio(splitPlan.units.isEmpty && splitRows == translated,
                         "a display split preserves linked translations without creating a duplicate")
        var removed = next
        removed.setCaptionText(originals[1],to:"")
        let unlinked = CaptionLayout.blocks(removed,track:plan.target.id){_ in nil}
        let blocked = try? CaptionDelivery(removed,projectID:"orphan"){_ in nil}
        let skip = try CaptionDelivery(removed,projectID:"orphan",tracks:[original.id]){_ in nil}
        try verifyStudio(CaptionReadiness(unlinked).missing == 1 && blocked == nil && skip.lanes.count == 1,
                         "lost source survives, export requires explicit exclusion or repair")
        let repair = EditorModel(slot:UUID().uuidString,background:true)
        defer { repair.forgetSlot() }
        repair.mutate { $0 = removed }
        repair.keepUnlinkedCaptions(plan.target.id)
        let restored = try CaptionDelivery(repair.project,projectID:"repaired"){_ in nil}
        try verifyStudio(restored.lanes.last?.manifest.cues.map(\.text) == lines &&
                         repair.project.captions == removed.captions, "keep detached text without rewriting source")
        repair.undo()
        try verifyStudio(repair.project == removed,"detaching translation is reversible")
        var missing = [CaptionTranslationPlan.Output]()
        missing.append(.init(ids:["u2"],parts:["Next line."]))
        let partial = try? plan.install([missing],in:p)
        try verifyStudio(partial == nil,"no partial publication")
        try verifyCaptionRetry(p)
        try await verifyDelivery(next,dir:dir)
        try verifyStudioStorage(next,dir:dir)
        try await verifyStudioBridge(next,dir:dir)
        let triple = CaptionStack.compose(CaptionStack.layers(next){_ in nil}.filter { $0.start<=1 && $0.end>1 },output:CGSize(width:1920,height:1080))
        try verifyStudio(triple.count == 3 && triple.allSatisfy{!$0.conflict},"third lane participates in auto-stacking")
        try verifyStudio(CaptionTime.label(76.5,duration:3599.9) == "01:16" && CaptionTime.label(76.5,duration:3600) == "00:01:16","whole sequence determines timestamp width")
        try verifyStudio(CaptionTime.caret("👨‍👩‍👧今天",utf16:1) == 0 && CaptionTime.caret("A你",utf16:2) == 2,"grapheme-safe insertion point")
        try verifyStudio(CaptionMovement.aligned(5,wasAligned:false,bypass:false) &&
                         !CaptionMovement.aligned(7,wasAligned:false,bypass:false) &&
                         CaptionMovement.aligned(9,wasAligned:true,bypass:false) &&
                         !CaptionMovement.aligned(11,wasAligned:true,bypass:false) &&
                         !CaptionMovement.aligned(0,wasAligned:true,bypass:true),"6/10pt snap hysteresis and Option bypass")
        if CommandLine.arguments.contains("--codex46") {
            let clean = EditorModel(slot:UUID().uuidString,background:true)
            clean.mutate { $0 = p }
            try await clean.translation.perform(clean,language:"en")
            let english = clean.captionBlocks
            try verifyStudio(english.count >= lines.count && clean.project.captionTracks.count == p.captionTracks.count+1 &&
                             english.contains{$0.text.contains("3.5%")} && clean.project.captions == p.captions,"real Codex CLI English track")
            try english.map(\.text).joined(separator:"\n").write(to:dir.appendingPathComponent("codex-English.txt"),atomically:true,encoding:.utf8)
            clean.undo()
            try verifyStudio(clean.project == p,"one undo removes verified Codex track")
            var en = p
            var cues = [SpeechCue]()
            for (i,line) in lines.enumerated() {
                cues.append(SpeechCue(words:[.init(start:Double(i)*3,end:Double(i)*3+2.6,text:line)]))
            }
            en.clips[1].captionSheet = cues
            clean.mutate { $0 = en }
            try await clean.translation.perform(clean,language:"zh")
            let chinese = clean.captionBlocks.map(\.text)
            try verifyStudio(chinese.joined().contains("3.5%") && CaptionLanguage.chinese(chinese.joined()) &&
                             !chinese.contains{$0.contains("。")},"real Codex CLI Chinese track")
            try chinese.joined(separator:"\n").write(to:dir.appendingPathComponent("codex-Chinese.txt"),atomically:true,encoding:.utf8)
        }
    }

    static func studioSnapshot<V:View>(_ root:V,width:CGFloat,height:CGFloat,url:URL,light:Bool = Theme.current.isLight,dragSurface:Bool = false,
                                      test:((NSView) async throws -> Void)? = nil) async throws {
        let view = NSHostingView(rootView:root.frame(width:width,height:height)
            .environment(\.locale,UIStrings.locale).environment(\.colorScheme,light ? .light : .dark)
            .preferredColorScheme(light ? .light : .dark))
        let rect = NSRect(x:0,y:0,width:width,height:height)
        let window:NSWindow
        if dragSurface {
            let panel = NSPanel(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            panel.isFloatingPanel = false
            panel.becomesKeyOnlyIfNeeded = true
            window = panel
        } else {
            // Menu routing intentionally ignores panels. Other fixtures never
            // order their windows, even when testing keyboard navigation.
            window = NSWindow(contentRect:rect,styleMask:[.borderless],backing:.buffered,defer:false)
        }
        window.appearance = NSAppearance(named:light ? .aqua : .darkAqua)
        window.isReleasedWhenClosed = false
        window.contentView = view
        TestRuntime.mount(window)
        defer { window.orderOut(nil);window.contentView = nil }
        try await Task.sleep(for:.milliseconds(420))
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { throw MCPToolError("snapshot failed") }
        view.cacheDisplay(in:view.bounds,to:bitmap)
        try bitmap.representation(using:.jpeg,properties:[.compressionFactor:0.94])?.write(to:url)
        try await test?(view)
    }

    static func inspectWorkspace(_ model:EditorModel,asset:MediaAsset,dir:URL) async throws {
        let m = EditorModel(slot:UUID().uuidString,background:true)
        guard let a = await m.media.importFile(asset.url) else { throw MCPToolError("fixture reimport") }
        var p = model.project
        p.assets = [a]
        for i in p.clips.indices { p.clips[i].assetID = a.id }
        m.mutate { $0 = p }
        m.inspectorSection = .captions
        m.seek(to:1.02)
        m.mediaSelection = [a.id]
        m.saveEvent("街头访谈")
        m.saveEvent("补充镜头",includeSelection:false)
        m.filterEvent(.all)
        m.mediaSelection = [a.id]; m.focusArea(.media)
        m.browser.range.cursor = 240;m.performSource(.setIn)
        m.browser.range.cursor = 419;m.performSource(.setOut)
        try await studioSnapshot(AgentPanel(model:m,chat:m.agentChat),width:320,height:446,url:dir.appendingPathComponent("assistant-compact.jpg"))
        try await studioSnapshot(AgentPanel(model:m,chat:m.agentChat),width:384,height:624,url:dir.appendingPathComponent("assistant.jpg"))
        try await studioSnapshot(CaptionRecognitionSheet(model:m,draftText:"Claude Code，SkillHub，TanCool"),width:490,height:540,url:dir.appendingPathComponent("recognize.jpg"))
        try await studioSnapshot(LibraryView(model:m,media:m.media),width:384,height:570,url:dir.appendingPathComponent("library.jpg"))
        try await studioSnapshot(LibraryView(model:m,media:m.media),width:250,height:495,url:dir.appendingPathComponent("library-compact.jpg"))
        try verifyStudio(m.captionInspectorSourceID == a.id,"the selected source owns the inspector")
        m.showTimelineCaptions()
        try verifyStudio(m.captionInspectorSourceID == nil,"the timeline action explicitly returns to sequence captions")
        try await studioSnapshot(InspectorView(model:m),width:320,height:446,url:dir.appendingPathComponent("captions-compact.jpg"))
        try await studioSnapshot(InspectorView(model:m),width:384,height:590,url:dir.appendingPathComponent("captions.jpg")) { root in
            @MainActor func find(_ view:NSView) -> [CaptionNativeText] {
                if let text = view as? CaptionNativeText { return [text] }
                return view.subviews.flatMap(find)
            }
            let views = find(root)
            guard let text = views.first(where:{$0.string == "我们今天做剪辑"}),let window = text.window else {
                throw MCPToolError("native rows are not visible")
            }
            let rows = m.captionBlocks
            guard window.makeFirstResponder(text),let enter = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,characters:"\r",
                charactersIgnoringModifiers:"\r",isARepeat:false,keyCode:36) else { throw MCPToolError("cannot focus native row") }
            text.setSelectedRange(NSRange(location:4,length:0))
            text.keyDown(with:enter)
            try await Task.sleep(for:.milliseconds(240))
            try verifyStudio(m.captionBlocks.count == rows.count+1 && m.captionBlocks[2] == rows[1],"native Return inserts a row")
            let next = window.firstResponder as? CaptionNativeText
            try verifyStudio(next?.string == "做剪辑" && next?.selectedRange().location == 0,"native caret moved to new row")
            try await verifyCaptionEditor(m,window,rows)
        }
        try await verifyCaptionScroll(m)
        try await studioSnapshot(TimelinePanel(model:m),width:1280,height:320,url:dir.appendingPathComponent("timeline.jpg"))
    }
}
