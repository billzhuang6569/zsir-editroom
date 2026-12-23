import AppKit
import Combine

/// A project-level reference, not a copy of the media or a second timeline.
/// Timeline excerpts keep their original slot. Raw asset quotes use the shared pool.
struct ContentShelfItem: Identifiable, Equatable, Codable {
    var id = UUID()
    let selection: ContentSelection
    let slot: String?
}

/// The text anchor changes on scroll and the insertion line changes on drag.
/// Keep those invalidations out of the editor and timeline.
@MainActor final class ContentFloatingState: ObservableObject {
    @Published var anchor: CGRect?
    @Published var insertion: Int?
    weak var list: NSView?
    weak var trigger: NSView?
}

extension EditorModel {
    var contentShelf: [ContentShelfItem] { book.contentShelf ?? [] }

    func contentItem(_ quote: ContentSelection) -> ContentShelfItem {
        ContentShelfItem(selection: quote, slot: quote.assetID == nil ? book.current.slot : nil)
    }

    func shelveContent() {
        let session = contentSession
        guard let quote = session.selection else { return }
        let item = contentItem(quote)
        guard (try? quote.checked(in:session.document)) != nil else {
            session.message = ui("文稿已更新，请重新选择。","The transcript changed. Select the passage again.")
            return
        }
        var items = contentShelf
        session.clearSelection()
        if let i = items.firstIndex(where: { $0.slot == item.slot && $0.selection.assetID == quote.assetID &&
            $0.selection.first == quote.first && $0.selection.last == quote.last }) {
            // Re-selecting an edited quote repairs the old reference in place.
            items[i] = ContentShelfItem(id:items[i].id,selection:quote,slot:item.slot)
            setContentShelf(items)
            session.shelfOpen = true
            return
        }
        items.append(item)
        setContentShelf(items)
    }

    func removeContentItem(_ id: UUID) {
        setContentShelf(contentShelf.filter { $0.id != id })
    }

    /// 'before' is an insertion boundary in the original list, including its end.
    func moveContentItem(_ id: UUID, before: Int) {
        var items = contentShelf
        guard let from = items.firstIndex(where:{ $0.id == id }), (0...items.count).contains(before),
              from != before, from + 1 != before else { return }
        let item = items.remove(at:from)
        items.insert(item,at:before > from ? before - 1 : before)
        setContentShelf(items)
    }

    func originalTimeline(for item: ContentShelfItem) -> Project? {
        guard let slot = item.slot, slot != book.current.slot,
              var other = book.timelines.first(where: { $0.slot == slot })?.edit else { return nil }
        other.usePool(of:project)
        return other
    }

    struct ShelfReading {
        let item:ContentShelfItem
        let part:ContentEdit.Part?
        let reason:String?
        var available:Bool { part != nil }
        var quote:ContentSelection { part?.selection ?? item.selection }
    }

    /// One document per source per validation pass. Keep bad rows visible and
    /// removable. A cart drag can advertise its usable subset before release.
    /// Plain selection and programmatic inserts remain strictly all-or-nothing.
    func readPassages(_ items:[ContentShelfItem],checkFiles:Bool = true) -> [ShelfReading] {
        enum Key: Hashable { case asset(UUID), timeline(String) }
        var docs: [Key:ContentDocument] = [:]
        var sources: [String:Project] = [:]
        var available:[UUID:Bool] = [:]
        let current = book.current.slot
        let saved = Dictionary(contentShelf.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
        return items.map { item in
            let quote = item.selection
            func failed(_ reason:String) -> ShelfReading { .init(item:item,part:nil,reason:reason) }
            let key = quote.assetID.map(Key.asset) ?? .timeline(item.slot ?? current)
            var original:Project?
            if let asset = quote.assetID {
                guard project.asset(asset) != nil else { return failed(ui("原素材已移除","Source removed")) }
            } else {
                guard let slot = item.slot else { return failed(ui("找不到原时间线","Original timeline missing")) }
                if slot != current {
                    guard let source = sources[slot] ?? originalTimeline(for:item) else {
                        return failed(ui("原时间线已移除","Timeline removed"))
                    }
                    sources[slot] = source
                    original = source
                }
            }
            if docs[key] == nil { docs[key] = contentDocument(quote.assetID, project:original) }
            guard let doc = docs[key], let range = try? doc.resolve(quote.first,quote.last) else {
                return failed(ui("原选段已变化，请重新选择","Passage changed. Select it again."))
            }
            let live = ContentSelection(doc,range)
            // A corrected spelling is not a different media excerpt. Both
            // source-time anchors and the exact time span must still agree.
            let sameSource = live.assetID != nil && abs(live.start-quote.start) < 0.000001 && abs(live.end-quote.end) < 0.000001
            let moved = live.assetID == nil && live.text == quote.text && abs(live.length-quote.length) < 0.000001
            guard live == quote || (saved[item.id] == item && (sameSource || moved)) else {
                return failed(ui("原话或时间已变化，请重新选择","Wording or timing changed. Select it again."))
            }
            if checkFiles {
                let ids = live.assetID.map { [$0] } ?? (original ?? project).clips.compactMap {
                    $0.start < live.end && $0.end > live.start ? $0.assetID : nil
                }
                for id in Set(ids) {
                    if available[id] == nil {
                        if let asset = project.asset(id), !media.isOffline(asset), let stamp = media.playbackStamps[id] {
                            available[id] = MediaStore.FileStamp(asset.url.path) == stamp
                        } else { available[id] = false }
                    }
                    guard available[id] == true else {
                        return failed(ui("请检查原素材是否已载入或需要重新链接","Check that the source is loaded and linked."))
                    }
                }
            }
            return ShelfReading(item:item,part:ContentEdit.Part(selection:live,source:original),reason:nil)
        }
    }

    func contentParts(_ items: [ContentShelfItem]) throws -> [ContentEdit.Part] {
        try readPassages(items,checkFiles:false).enumerated().map { index, row in
            guard let part = row.part else {
                throw MCPToolError(ui("第 \(index+1) 段","Passage \(index+1)") + " · " + (row.reason ?? ""))
            }
            return part
        }
    }

    /// Match by source time and clip, not by text. The same sentence can occur
    /// on two cameras or several times on one timeline. Prefer the original track.
    func editContentCaption() {
        let session = contentSession
        guard let quote = session.selection else { return }
        let doc = contentDocument(quote.assetID)
        guard let range = try? quote.checked(in:doc) else {
            session.message = ui("文稿已更新，请重新选择。","The transcript changed. Select the passage again.")
            return
        }
        if let id = quote.assetID {
            // A source quotation has no timeline owner. Address its own clock
            // even if the same words were never used, or used on several cuts.
            let rows = inspectorRows(id)
            for word in doc.words[range] {
                let t = Double(word.anchor)/1_000_000
                let match = rows.first(where:{ $0.covered.contains { abs($0 - t) < 0.000001 } }) ??
                    rows.first(where:{ $0.start < word.end && ($0.words.last?.end ?? $0.end) > word.start })
                guard let block = match else { continue }
                session.clearSelection()
                releaseCaptions()
                seekSourceCaption(id,at:block.start,until:block.end)
                inspectorSection = .captions
                sourceCaptionSelection = [block.id]
                captionEditRequest = block.id
                return
            }
            session.message = ui("这段的素材字幕已隐藏或发生变化，请重新选取。","The source caption changed or is hidden. Select again.")
            return
        }
        guard let track = project.captions, track.retired != true else {
            session.message = ui("请在字幕面板中从素材补齐字幕，或识别时间线。","Use source captions or transcribe the timeline in Captions.")
            return
        }
        guard !track.locked, !edits.subtitleLocks.contains(book.current.slot) else {
            session.message = ui("请先解锁原文字幕轨道。","Unlock the original caption track first.")
            return
        }
        let rows = blocks(on:track.id)
        var target: CaptionBlock?
        for w in doc.words[range] {
            let t = Double(w.anchor)/1_000_000
            target = rows.first { row in
                guard w.owner == row.clipID.uuidString + "/" + row.assetID.uuidString else { return false }
                return row.covered.contains { abs($0 - t) < 0.000001 }
            }
            if target != nil { break }
        }
        guard let block = target else {
            session.message = ui("这段原声还没有可编辑的时间线字幕。",
                                 "This passage has no editable timeline caption yet.")
            return
        }
        session.clearSelection()
        selectCaptionTrack(track.id)
        jumpContent(to:block.start)
        focusCaptions()
        selectCaptions([block.id])
        captionEditRequest = block.id
    }
}
