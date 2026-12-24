import CryptoKit
import Foundation

/// Path and stat identify a read in progress, never an archive entry. Always hash
/// the original, including when a MediaRuntime is backed by a playable copy.
struct TranscriptSource: Codable, Equatable {
    let digest: String
    let audio: String
    let language: String

    static func identify(_ file: URL, audio: String, language: String) throws -> Self {
        guard let before = MediaStore.FileStamp(file.path), before.size > 0 else {
            throw CocoaError(.fileReadUnknown)
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256(), bytes: Int64 = 0
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data:data)
            bytes += Int64(data.count)
        }
        guard before == MediaStore.FileStamp(file.path), bytes == before.size else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return Self(digest:hash.finalize().map { String(format:"%02x",$0) }.joined(),
                    audio:audio,language:Locale(identifier:language).identifier(.bcp47))
    }
}

/// This is the whole allow-list. No timeline takes, translations, local review
/// state, styles, media paths or project identifiers are stored in the archive.
struct TranscriptEdition: Codable, Equatable {
    let sheet: SourceCaptions
    let breaks: ContentBreak.Map

    init?(_ source: SourceCaptions?, owner: UUID, breaks: ContentBreak.Map?) {
        guard var source, !source.partial, !source.cues.isEmpty,
              !source.cues.contains(where:{ $0.mixOnly == true || $0.words.contains { $0.uncertainSource == true } })
        else { return nil }
        source.changes = nil
        for i in source.cues.indices {
            source.cues[i].hidden = nil
            source.cues[i].proposal = nil
            source.cues[i].review = nil
        }
        sheet = source
        var map = ContentBreak.Map()
        for (k,v) in breaks ?? [:] where k.hasPrefix(owner.uuidString + ":") {
            map[String(k.dropFirst(owner.uuidString.count))] = v
        }
        self.breaks = map
    }

    init?(_ p: Project, owner: UUID) {
        self.init(p.sourceCaptions?[owner],owner:owner,breaks:p.sourceBreaks?[owner])
    }

    func attach(to p: inout Project, owner: UUID, source: TranscriptSource, reviewing: Bool) {
        var next = sheet
        if let old = p.sourceCaptions?[owner] {
            let hidden = Set(old.cues.filter { $0.hidden == true }.map(\.id))
            for i in next.cues.indices where hidden.contains(next.cues[i].id) { next.cues[i].hidden = true }
            if reviewing { next.recordChanges(since:old) }
        }
        if p.sourceCaptions == nil { p.sourceCaptions = [:] }
        p.sourceCaptions?[owner] = next
        if p.transcriptSources == nil { p.transcriptSources = [:] }
        p.transcriptSources?[owner] = source
        if !breaks.isEmpty || reviewing {
            var pool = p.sourceBreaks ?? [:]
            pool[owner] = breaks.isEmpty ? nil : Dictionary(uniqueKeysWithValues:breaks.map { (owner.uuidString + $0.key,$0.value) })
            p.sourceBreaks = pool.isEmpty ? nil : pool
        }
    }
}

/// Serializes compare-and-publish from asynchronous saves. A revision points to
/// its *saved* base, not the archive's newest revision. Undo/save may therefore
/// append identical text without changing another branch's ancestry.
actor TranscriptArchive {
    static let shared = TranscriptArchive(root: Transcripts.folder.appendingPathComponent("Sources-v1"))
    let root: URL
    init(root: URL) { self.root = root }

    struct Choice: Equatable {
        var preferred: TranscriptEdition?
        var alternatives: [TranscriptEdition] = []
    }
    private struct Revision: Codable {
        let parent: Int?
        let edition: TranscriptEdition
        let origin: String
    }
    private struct History: Codable {
        let key: TranscriptSource
        var entries = [Revision]()
        var tips: [Int] {
            let ancestors = Set(entries.compactMap(\.parent))
            return entries.indices.filter { !ancestors.contains($0) }
        }
        var choice: Choice {
            let heads = tips
            guard var base = heads.first else { return Choice() }
            if heads.count == 1 { return Choice(preferred:entries[base].edition) }
            let options = heads.map { entries[$0].edition }
            for head in heads.dropFirst() {
                var peer = head
                while peer != base {
                    guard let parent = entries[max(base,peer)].parent else { return Choice(alternatives:options) }
                    if peer > base { peer = parent } else { base = parent }
                }
            }
            return Choice(preferred:entries[base].edition,alternatives:options)
        }
    }

    private func path(_ key: TranscriptSource) -> URL {
        let bytes = Data("\(key.digest)|\(key.audio)|\(key.language)".utf8)
        let name = SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined()
        return root.appendingPathComponent(name + ".json")
    }

    private func read(_ key: TranscriptSource) -> History {
        guard let data = try? Data(contentsOf:path(key)),
              let h = try? JSONDecoder().decode(History.self,from:data), h.key == key,
              h.entries.enumerated().allSatisfy({ i,r in r.parent.map { $0 >= 0 && $0 < i } ?? true })
        else { return History(key:key) }
        return h
    }

    func lookup(_ key: TranscriptSource) -> Choice { read(key).choice }

    /// Recovery copies can be ahead of a named document. Only the latter
    /// can vouch for a saved revision when rebuilding a lost local index.
    func rebuild(_ value: TranscriptEdition, for key: TranscriptSource, owner: UUID, from url: URL) {
        guard let data = try? Data(contentsOf:url),
              let doc = try? JSONDecoder().decode(SavedDocument.self,from:data),
              doc.project.transcriptSources?[owner] == key,
              TranscriptEdition(doc.project,owner:owner) == value else { return }
        _ = try? publish(value,for:key,parent:nil,origin:"project",automatic:true)
    }

    @discardableResult
    func publish(_ value: TranscriptEdition, for key: TranscriptSource, parent: TranscriptEdition?,
                 origin: String, automatic: Bool = false) throws -> Choice {
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        let url = path(key)
        // A second running build can be publishing the same file.
        let fd = open(url.path + ".lock", O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw CocoaError(.fileWriteUnknown) }
        var h = read(key)
        let heads = h.tips
        if heads.contains(where:{ h.entries[$0].edition == value }) ||
            (!heads.isEmpty && (automatic || parent == value)) { return h.choice }
        var base = parent.flatMap { old in h.entries.lastIndex { $0.edition == old } }
        if base == nil, let parent, parent != value {
            h.entries.append(Revision(parent:nil,edition:parent,origin:"project"))
            base = h.entries.count - 1
        }
        h.entries.append(Revision(parent:base,edition:value,origin:origin))
        try JSONEncoder().encode(h).write(to:url,options:.atomic)
        return h.choice
    }
}
