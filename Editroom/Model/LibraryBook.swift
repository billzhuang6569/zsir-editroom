import Foundation

/// One .room owns the pool. Its current edit stays in SavedDocument.project so legacy
/// single-timeline documents need no migration. Only inactive edits carry a snapshot.
struct LibraryBook: Codable, Equatable {
    struct Timeline: Codable, Equatable {
        var slot = UUID().uuidString
        var title: String
        var closed = false
        var edit: Project?
    }
    struct Event: Identifiable, Codable, Equatable {
        let id: UUID
        var name: String
        var members: Set<UUID> = []
    }
    var name: String?
    var timelines = [Timeline(title: ui("时间线 1","Timeline 1"))]
    var events: [Event] = []
    // Optional for .room documents saved before the transcript shelf existed.
    var contentShelf: [ContentShelfItem]?
    var current: Timeline { timelines.first { $0.edit == nil }! }
    var valid: Bool {
        timelines.filter { $0.edit == nil }.count == 1 && !current.closed &&
            Set((contentShelf ?? []).map(\.id)).count == (contentShelf?.count ?? 0) &&
            Set(timelines.map(\.slot)).count == timelines.count
    }
    var referenced: Set<UUID> {
        Set(timelines.flatMap { $0.edit?.clips.compactMap(\.assetID) ?? [] })
    }
}

enum EventFilter: Hashable {
    case all, unassigned, event(UUID)
}

extension Project {
    /// Shared data must never be restored from a parked edit.
    mutating func usePool(of pool: Project) {
        assets = pool.assets
        folders = pool.folders
        hiddenMedia = pool.hiddenMedia
        captionStylePresets = pool.captionStylePresets
        sourceCaptions = pool.sourceCaptions
        transcriptSources = pool.transcriptSources
        inactiveSourceAudioEditions = pool.inactiveSourceAudioEditions
        sourceBreaks = pool.sourceBreaks
    }
}

extension LibraryBook {
    mutating func park(_ edit: Project) {
        guard let index = timelines.firstIndex(where: { $0.edit == nil }) else { return }
        var parked = edit
        parked.usePool(of: Project())
        timelines[index].edit = parked
    }
}

/// Only the classification delta is reversible here. Never restore the project's
/// media list, parked timelines or filesystem state while undoing a move.
struct LibraryEventChange {
    let before: [LibraryBook.Event]
    let after: [LibraryBook.Event]
    let levels: [String:Int]
    func apply(_ current: [LibraryBook.Event], forward: Bool, assets: Set<UUID>) -> [LibraryBook.Event]? {
        let source = forward ? before : after, target = forward ? after : before
        guard source.map(\.id) == current.map(\.id) else { return nil }
        let from = Dictionary(uniqueKeysWithValues:source.map { ($0.id, $0) })
        let to = Dictionary(uniqueKeysWithValues:target.map { ($0.id, $0) })
        let live = Dictionary(uniqueKeysWithValues:current.map { ($0.id, $0) })
        let keys = Set(from.keys).union(to.keys)
        let changed = keys.filter { from[$0] != to[$0] }
        guard changed.allSatisfy({ from[$0] == live[$0] }) else { return nil }
        var result = target.map { changed.contains($0.id) ? $0 : live[$0.id] ?? $0 }
        var members = Set<UUID>()
        for index in result.indices {
            result[index].members.formIntersection(assets)
            guard members.isDisjoint(with:result[index].members) else { return nil }
            members.formUnion(result[index].members)
        }
        return result
    }
}
